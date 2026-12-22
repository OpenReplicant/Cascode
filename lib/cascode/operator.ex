defmodule Cascode.Operator do
  @moduledoc """
  An operator answers one bounded question in a skill's tree, or is not sure.

  The skill says what is asked, in `system1/operators.json`, and nothing about who answers:

      {"needs-lookup": {"question": "Must this be looked up before it is answered?",
                        "input": ["text"], "output": ["lookup", "answer"]}}

  The deployment says what fills it, by the same name (`Cascode.Tier.Skills`, `:operators`):

      %{"needs-lookup" => [run: {MyClassifier, :scores, []}, cuts: %{"lookup" => 0.62, "answer" => 0.91}, by: "bge-lr-3"]}

  `:run` (`{module, function, args}`, called as `apply(m, f, [given | args])`, or a function of one argument) is a rule, a
  lookup, a classifier, a decision model or a language model: whatever takes the contract's input and gives its output can
  replace what was there. It is given the `input` fields only, as a map by path, and returns

  - `{:ok, value}`, one of `output`;
  - `{:ok, %{value => score}}`, which `:cuts` turn into one of `output`;
  - `:not_sure`, or `{:error, reason}`.

  **A score never leaves the operator as a confidence.** A value is said when its score reaches its cut and no other
  value's does; anything else is not sure. A value without a cut is never said. Cuts belong to one filler and one
  question, and `cuts/2` fits them on labelled cases.

  A field that is missing, an answer outside `output`, a crash and more than `:time` ms (5000) are all not sure, so a tree
  goes on by its `else`. What was asked and said, with the scores, goes to the ledger: those are the cases the next filler
  is made from.

  Cuts hold for inputs like those they were fitted on. `:check` has a share of the answers judged again later, and stops
  those that no longer keep what was promised (`Cascode.Operator.Check`).
  """

  alias Cascode.Condition

  @enforce_keys [:name, :input, :output, :run]
  defstruct [:name, :input, :output, :run, :by, :check, cuts: %{}, time: 5_000]

  @type t :: %__MODULE__{}

  @doc "Raises `ArgumentError` unless `contracts`, the content of `operators.json`, is well formed."
  def check!(contracts) when is_map(contracts) do
    for {name, c} <- contracts do
      ok =
        match?(%{"question" => q, "input" => [_ | _], "output" => [_, _ | _]} when is_binary(q), c) and map_size(c) == 3 and
          Enum.all?(c["input"] ++ c["output"], &is_binary/1) and c["output"] == Enum.uniq(c["output"])

      ok ||
        raise ArgumentError, "operator #{name} needs a question, input fields and two or more outputs: #{inspect(c)}"
    end

    :ok
  end

  def check!(c), do: raise(ArgumentError, "operators.json is a map of operators by name: #{inspect(c)}")

  @doc "The operator `name` of `contract`, filled as `filler` says; raises `ArgumentError` if they do not fit."
  @spec new!(String.t(), map, keyword) :: t
  def new!(name, contract, filler) do
    op = struct!(__MODULE__, [name: name, input: contract["input"], output: contract["output"]] ++ filler)

    unless is_function(op.run, 1) or match?({m, f, a} when is_atom(m) and is_atom(f) and is_list(a), op.run),
      do: raise(ArgumentError, "operator #{name}: :run is {module, function, args} or a function of one argument")

    unless is_map(op.cuts) and Enum.all?(op.cuts, fn {v, c} -> v in op.output and is_number(c) end),
      do: raise(ArgumentError, "operator #{name}: :cuts are numbers by output #{inspect(op.output)}")

    if op.check, do: %{op | check: Cascode.Operator.Check.new!(op, op.check)}, else: op
  end

  @doc "Asks it: one of its outputs, or `nil` when it is not sure, and what to record."
  @spec ask(t, map) :: {String.t() | nil, map}
  def ask(%__MODULE__{} = op, input) do
    began = System.monotonic_time(:millisecond)
    given = Map.new(op.input, &{&1, Condition.lookup(input, &1)})
    missing = for {path, :missing} <- given, do: path

    result = if missing == [], do: call(op, given), else: {:error, "no #{Enum.join(missing, ", ")} in the input"}
    {said, more} = said(result, op)

    record =
      %{"operator" => op.name, "said" => said, "ms" => System.monotonic_time(:millisecond) - began}
      |> Map.merge(more)
      |> Map.merge(if op.by, do: %{"by" => op.by}, else: %{})

    {said, record}
  end

  # in a process of its own, so that neither a crash nor a hang reaches the loop
  defp call(%{run: run, time: time}, given) do
    {pid, ref} =
      spawn_monitor(fn ->
        exit(
          try do
            {:ran,
             if(is_function(run), do: run.(given), else: apply(elem(run, 0), elem(run, 1), [given | elem(run, 2)]))}
          catch
            kind, e -> {:ran, {:error, "it crashed: " <> String.slice(Exception.format_banner(kind, e), 0, 200)}}
          end
        )
      end)

    receive do
      {:DOWN, ^ref, _, _, {:ran, result}} -> result
      {:DOWN, ^ref, _, _, _} -> {:error, "it was killed"}
    after
      time ->
        Process.demonitor(ref, [:flush])
        Process.exit(pid, :kill)
        {:error, "no answer in #{time} ms"}
    end
  end

  defp said({:ok, scores}, op) when is_map(scores) do
    if Enum.all?(scores, fn {v, s} -> v in op.output and is_number(s) end) do
      case for {v, s} <- scores, cut = op.cuts[v], s >= cut, do: v do
        [value] -> {value, %{"scores" => scores}}
        _ -> {nil, %{"scores" => scores}}
      end
    else
      {nil, %{"reason" => "it gave something other than scores of its outputs"}}
    end
  end

  defp said({:ok, value}, op) do
    if value in op.output, do: {value, %{}}, else: {nil, %{"reason" => "it answered outside its outputs"}}
  end

  defp said(:not_sure, _op), do: {nil, %{}}
  defp said({:error, reason}, _op), do: {nil, %{"reason" => if(is_binary(reason), do: reason, else: inspect(reason))}}
  defp said(_, _op), do: {nil, %{"reason" => "it returned neither an answer nor an error"}}

  @doc """
  Cuts fitted on labelled cases, `[{scores, right_value}]`: for each value the lowest score from which it was right often
  enough. Often enough is the lower end of a Wilson interval (one-sided, 95%) at or above `:target` (0.9), so few cases
  give no cut: 25 without a miss are the fewest for 0.9. A value that never gets there has none, and is never said.

  The cut is chosen by looking at these cases, so how good it is has to be measured on others. This fits; it does not
  judge.
  """
  @spec cuts([{map, String.t()}], keyword) :: %{String.t() => number}
  def cuts(cases, opts \\ []) do
    target = Keyword.get(opts, :target, 0.9)

    for value <- cases |> Enum.flat_map(fn {s, _} -> Map.keys(s) end) |> Enum.uniq(),
        cut = cut(value, cases, target),
        into: %{},
        do: {value, cut}
  end

  defp cut(value, cases, target) do
    cases
    |> Enum.filter(fn {s, _} -> is_map_key(s, value) end)
    |> Enum.group_by(fn {s, _} -> s[value] end, fn {_, right} -> right == value end)
    |> Enum.sort(:desc)
    |> Enum.reduce({0, 0, nil}, fn {score, rights}, {k, n, best} ->
      {k, n} = {k + Enum.count(rights, & &1), n + length(rights)}
      {k, n, if(wilson(k, n) >= target, do: score, else: best)}
    end)
    |> elem(2)
  end

  @doc "The lower end of the one-sided 95% Wilson interval of `k` right in `n`."
  def wilson(_k, 0), do: 0.0

  def wilson(k, n) do
    z = 1.6449
    p = k / n
    (p + z * z / (2 * n) - z * :math.sqrt(p * (1 - p) / n + z * z / (4 * n * n))) / (1 + z * z / n)
  end
end
