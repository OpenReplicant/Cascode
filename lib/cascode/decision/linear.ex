defmodule Cascode.Decision.Linear do
  @moduledoc """
  An implementation for a decision (`Cascode.Decision`) made from labelled examples when the loop starts: logistic regression on a
  text embedding. There are no weights to ship or keep; the examples are the model.

      embed = Cascode.Decision.Linear.embedder("http://127.0.0.1:8094/v1")
      {:ok, skill} = Cascode.Skill.load("skills/look-up")
      {:ok, implementation} = Cascode.Decision.Linear.fit(Cascode.Skill.examples(skill, "needs-lookup"), embed: embed)
      {Cascode.Tier.Skills, dirs: ["skills/look-up"], implementations: %{"needs-lookup" => implementation}}

  Each output has a score of its own, from 0 to 1. The cuts are fitted on the examples too, each scored by a model that was
  not given it (`:folds`), so an output with too few examples gets none and is never said (`Cascode.Decision.cuts/2`).
  They hold for inputs like the examples; whether it may take over is measured on other cases, by the judge.
  """

  alias Cascode.{HTTP, JSON, Decision}

  @doc """
  The implementation, or why there is none. Options: `:embed` (required), a function from a text to `{:ok, vector}` or
  `{:error, reason}`; `:strength` (10.0), how closely it follows the examples; `:folds` (5); `:target` (0.9), of the cuts.
  """
  @spec fit([map], keyword) :: {:ok, keyword} | {:error, term}
  def fit(examples, opts) do
    embed = Cascode.Options.fetch!(opts, :embed)
    strength = Keyword.get(opts, :strength, 10.0)
    folds = Keyword.get(opts, :folds, 5)
    outputs = examples |> Enum.map(& &1["output"]) |> Enum.uniq() |> Enum.sort()

    with :ok <- if(length(outputs) < 2, do: {:error, "examples of one output teach nothing"}, else: :ok),
         {:ok, vectors} <- all(examples, &vector(&1["input"], embed)) do
      rows = Enum.zip(vectors, Enum.map(examples, & &1["output"]))

      # dealt out by output, so that every part holds some of each
      dealt = rows |> Enum.sort_by(&elem(&1, 1)) |> Enum.with_index(&{rem(&2, folds), &1})

      unseen =
        0..(folds - 1)
        |> Task.async_stream(
          fn fold ->
            weights = train(for({f, row} <- dealt, f != fold, do: row), outputs, strength)
            for {^fold, {v, output}} <- dealt, do: {scores(v, weights), output}
          end,
          timeout: :infinity
        )
        |> Enum.flat_map(fn {:ok, scored} -> scored end)

      weights = train(rows, outputs, strength)
      id = :crypto.hash(:sha256, :erlang.term_to_binary(weights)) |> Base.encode16(case: :lower) |> String.slice(0, 8)

      run = fn input ->
        with {:ok, v} <- vector(input, embed), do: {:ok, scores(v, weights)}
      end

      {:ok, [run: run, cuts: Decision.cuts(unseen, Keyword.take(opts, [:target])), by: "linear-#{id}"]}
    end
  end

  @doc "An `:embed` for an OpenAI-compatible server at `url` (ending in `/v1`). Options: `:model`, `:api_key`, `:time` (ms, 4000)."
  def embedder(url, opts \\ []) do
    fn text ->
      key = if opts[:api_key], do: [{"authorization", "Bearer " <> opts[:api_key]}], else: []
      body = JSON.encode!(Map.merge(%{"input" => text}, if(opts[:model], do: %{"model" => opts[:model]}, else: %{})))
      headers = [{"content-type", "application/json"} | key]

      with {:ok, 200, answer} <- HTTP.fetch("POST", url <> "/embeddings", headers, body, opts[:time] || 4_000),
           {:ok, %{"data" => [%{"embedding" => [_ | _] = vector}]}} <- JSON.decode(answer) do
        {:ok, vector}
      else
        {:ok, status, _} -> {:error, "the embedder answered #{status}"}
        {:error, reason} -> {:error, "the embedder did not answer: #{inspect(reason)}"}
        _ -> {:error, "the embedder gave no vector"}
      end
    end
  end

  # one field is its text; several are read as lines, in the order of their names
  defp vector(input, embed) do
    text = input |> Enum.sort() |> Enum.map_join("\n", fn {_, v} -> if is_binary(v), do: v, else: JSON.encode!(v) end)

    with {:ok, v} <- embed.(text) do
      size = :math.sqrt(dot(v, v))
      # the last number is the same for all, so that a boundary need not go through zero
      {:ok, if(size == 0, do: v, else: Enum.map(v, &(&1 / size))) ++ [1.0]}
    end
  end

  defp all(items, f) do
    items
    |> Enum.reduce_while({:ok, []}, fn item, {:ok, acc} ->
      case f.(item) do
        {:ok, v} -> {:cont, {:ok, [v | acc]}}
        error -> {:halt, error}
      end
    end)
    |> then(&with {:ok, vs} <- &1, do: {:ok, Enum.reverse(vs)})
  end

  defp scores(v, weights), do: Map.new(weights, fn {output, w} -> {output, sigmoid(dot(v, w))} end)

  # each output against the rest. The weights are a sum of the examples, so only that many numbers are looked for, by
  # gradient descent with momentum, which has settled well before the last step
  defp train(rows, outputs, strength) do
    vectors = Enum.map(rows, &elem(&1, 0))
    gram = for a <- vectors, do: Enum.map(vectors, &dot(a, &1))
    # no step may be longer than the steepest curve allows; the largest row sum bounds it
    widest = gram |> Enum.map(fn row -> row |> Enum.map(&abs/1) |> Enum.sum() end) |> Enum.max()
    rate = 1 / (1 + strength * widest / 4)
    rest = (1 - :math.sqrt(rate)) / (1 + :math.sqrt(rate))
    zero = Enum.map(rows, fn _ -> 0.0 end)

    for output <- outputs do
      right = for {_, o} <- rows, do: if(o == output, do: 1.0, else: 0.0)

      {share, _} =
        Enum.reduce(1..300, {zero, zero}, fn _, {a, before} ->
          ahead = Enum.zip_with(a, before, fn x, y -> x + rest * (x - y) end)

          next =
            Enum.zip_with([ahead, gram, right], fn [x, row, r] ->
              x - rate * (x + strength * (sigmoid(dot(row, ahead)) - r))
            end)

          {next, a}
        end)

      {output, combine(vectors, share)}
    end
  end

  defp combine([first | _] = vectors, share) do
    Enum.zip_reduce(vectors, share, Enum.map(first, fn _ -> 0.0 end), fn v, s, sum ->
      Enum.zip_with(sum, v, fn x, y -> x + s * y end)
    end)
  end

  defp sigmoid(x) when x > 500, do: 1.0
  defp sigmoid(x) when x < -500, do: 0.0
  defp sigmoid(x), do: 1 / (1 + :math.exp(-x))

  defp dot(a, b), do: dot(a, b, 0.0)
  defp dot([x | a], [y | b], sum), do: dot(a, b, sum + x * y)
  defp dot([], [], sum), do: sum
end
