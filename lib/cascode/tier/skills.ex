defmodule Cascode.Tier.Skills do
  @moduledoc """
  Compiled skills: the skill whose triggers apply decides by its fast-path, or abstains.

      {Cascode.Tier.Skills, dirs: ["skills/order-desk"]}

  A skill's tree may ask operators (`Cascode.Operator`). `:operators` says what fills each, by name:

      {Cascode.Tier.Skills, dirs: ["skills/look-up"], operators: %{"needs-lookup" => [run: {MyModel, :scores, []}, cuts: %{...}]}}

  A skill that asks one nothing fills is left out with a warning, as a stale one is.

  `init/2` loads the folders (`Cascode.Skill`) and compiles their triggers and fast-paths. A stale skill, or a folder
  that is not a v0.1 skill, is left out with a logged warning: its inputs go on to the next tier, and the other skills
  keep running. A skill with no fast-path has nothing to decide with and is passed over. When two skills apply at the
  same priority, neither decides.

  An answer names the skill and its version in the ledger: `"by" => %{"skill" => name, "sha256" => manifest hash}`,
  and `"asked"` when it asked operators: what each said, its scores and its time. An abstention that asked says so too.

  What an operator says may have been stopped, because its checks no longer bear it out (`Cascode.Operator.Check`). It is
  not sure then, with the `"reason"` `"stopped"` and what it would have said under `"stopped"`. That is all of the checks
  that comes here.
  """
  @behaviour Cascode.Tier

  alias Cascode.{FastPath, Ledger, Operator, Skill, Triggers}
  require Logger

  @impl true
  def init(opts, _taught) do
    fillers = Keyword.get(opts, :operators, %{})

    skills =
      opts |> Keyword.fetch!(:dirs) |> Enum.flat_map(&live/1) |> Enum.filter(&(&1.fast_path && filled?(&1, fillers)))

    names = Enum.map(skills, & &1.name)
    names == Enum.uniq(names) || raise ArgumentError, "two skills have one name: #{inspect(names -- Enum.uniq(names))}"

    {:ok,
     %{
       index: Triggers.index(for s <- skills, do: {s.name, s.triggers}),
       skills:
         Map.new(skills, fn s ->
           operators = for {name, _} <- FastPath.asks(s.fast_path), into: %{}, do: {name, operator(s, name, fillers)}
           {s.name, {FastPath.compile(s.fast_path), operators, %{"skill" => s.name, "sha256" => s.sha256}}}
         end)
     }}
  end

  @doc "The operators its skills ask, `[{name, operator}]`."
  def operators(%{skills: skills}), do: for({_, {_, operators, _}} <- skills, op <- operators, do: op)

  @impl true
  def decide(input, state), do: decide_with(input, state, fn _ -> false end)

  @impl true
  def decide(input, state, ledger), do: {decide_with(input, state, &Ledger.stopped?(ledger, &1)), ledger}

  defp decide_with(input, %{index: index, skills: skills}, stopped?) do
    with {:ok, name} <- Triggers.match(index, input),
         {fast_path, operators, by} = Map.fetch!(skills, name) do
      step = FastPath.decide(fast_path, input)

      case FastPath.finish(step, &ask(Map.fetch!(operators, &1), input, stopped?)) do
        {:abstain, []} -> :abstain
        {:abstain, asked} -> {:abstain, Map.put(by, "asked", asked)}
        {{:answer, action, confidence}, []} -> {:answer, action, confidence, by}
        {{:answer, action, confidence}, asked} -> {:answer, action, confidence, Map.put(by, "asked", asked)}
      end
    else
      _ -> :abstain
    end
  end

  defp ask(operator, input, stopped?) do
    {said, record} = Operator.ask(operator, input)

    if said != nil and stopped?.({operator.name, operator.by, said}),
      do: {nil, Map.merge(record, %{"said" => nil, "reason" => "stopped", "stopped" => said})},
      else: {said, record}
  end

  defp operator(skill, name, fillers), do: Operator.new!(name, skill.operators[name], fillers[name])

  defp filled?(skill, fillers) do
    empty = for {name, _} <- FastPath.asks(skill.fast_path), not is_map_key(fillers, name), uniq: true, do: name
    if empty != [], do: Logger.warning("skill #{skill.name} will not run: nothing fills #{Enum.join(empty, ", ")}")
    empty == []
  end

  defp live(dir) do
    with {:ok, skill} <- Skill.load(dir), {:ok, skill} <- Skill.live(skill) do
      [skill]
    else
      {:error, {:stale, reasons}} ->
        Logger.warning("skill #{dir} is stale and will not run: #{Enum.join(reasons, "; ")}")
        []

      {:error, reason} ->
        Logger.warning("skill will not run: #{reason}")
        []
    end
  end
end
