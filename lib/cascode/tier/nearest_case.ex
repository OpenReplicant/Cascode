defmodule Cascode.Tier.NearestCase do
  @moduledoc """
  Nearest case: the answer given to the closest earlier cases, when those cases agree. A port of Python Cascode's
  NearestCase.

  `:embed` turns an input into a vector (`{module, function, args}`, called as `apply(m, f, [input | args])`); the
  loop imports no embedding model. Only cases taught by `:sources` (System 2 and people by default, never System 1's
  own answers) are kept, one per distinct input; teaching an input again replaces its case. It answers when at
  least `:agree` of the `:k` nearest cases (cosine similarity) reach `:min_similarity` and all chose the same action,
  with the nearest one's confidence capped at `:max_confidence`; otherwise it abstains. Neighbours are ordered by
  similarity, ties by case key, as in Python; the keys differ between the two (here the input's canonical JSON,
  there a SHA-256 of Python's JSON), so only exact ties between different cases can order differently.

  It starts from everything the ledger says was taught.

  Options: `:embed` (required), `:k` (3), `:agree` (2), `:min_similarity` (0.95), `:sources`, `:max_confidence` (0.85).
  """
  @behaviour Cascode.Tier
  alias Cascode.Tier

  @impl true
  def init(opts, taught) do
    k = Keyword.get(opts, :k, 3)
    agree = Keyword.get(opts, :agree, 2)
    if agree < 1 or agree > k, do: raise(ArgumentError, "agree must be between 1 and k")

    s = %{
      embed: Cascode.Options.fetch!(opts, :embed),
      k: k,
      agree: agree,
      min_similarity: Keyword.get(opts, :min_similarity, 0.95),
      sources: Keyword.get(opts, :sources, ["system2", "person"]),
      max: Keyword.get(opts, :max_confidence, 0.85),
      cases: %{}
    }

    {:ok, Tier.replay(__MODULE__, taught, s)}
  end

  @impl true
  def decide(input, s) do
    v = embed(s, input)

    close =
      s.cases
      |> Enum.map(fn {key, c} -> {key, cosine(v, c.vector), c} end)
      |> Enum.sort_by(fn {key, sim, _} -> {-sim, key} end)
      |> Enum.take(s.k)
      |> Enum.filter(fn {_, sim, _} -> sim >= s.min_similarity end)
      |> Enum.map(fn {_, _, c} -> c end)

    if length(close) >= s.agree and close |> Enum.map(& &1.action) |> Enum.uniq() |> length() == 1 do
      [c | _] = close
      {:answer, c.action, Tier.cap(c.confidence, s.max)}
    else
      :abstain
    end
  end

  @impl true
  def learn(input, answer, source, s), do: {:ok, if(source in s.sources, do: put(s, input, answer), else: s)}

  defp put(s, input, %{"action" => a} = answer) do
    c = %{action: a, confidence: answer["confidence"], vector: embed(s, input)}
    %{s | cases: Map.put(s.cases, Tier.key(input), c)}
  end

  defp embed(%{embed: {m, f, a}}, input), do: m |> apply(f, [input | a]) |> Enum.map(&(&1 * 1.0))

  @doc "Cosine similarity, 0.0 when either vector is all zeros."
  def cosine(a, b) do
    if length(a) != length(b), do: raise(ArgumentError, "vectors of different lengths")
    size = norm(a) * norm(b)
    if size == 0, do: 0.0, else: dot(a, b) / size
  end

  defp dot(a, b), do: Enum.zip(a, b) |> Enum.reduce(0.0, fn {x, y}, acc -> acc + x * y end)
  defp norm(a), do: :math.sqrt(dot(a, a))
end
