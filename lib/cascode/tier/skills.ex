defmodule Cascode.Tier.Skills do
  @moduledoc """
  Compiled skills: the skill whose triggers apply decides by its fast-path, or abstains.

      {Cascode.Tier.Skills, dirs: ["skills/order-desk"]}

  A skill's tree may ask what no condition can tell (`Cascode.Decision`). `:implementations` says what fills each, by name:

      {Cascode.Tier.Skills, dirs: ["skills/look-up"], implementations: %{"needs-lookup" => [run: {MyModel, :scores, []}, cuts: %{...}]}}

  A skill that asks one nothing fills is left out with a warning, as a stale one is.

  **An action can start a sub-agent.** An answer is the decision, and nothing is carried out. `:starts` names the actions
  that are work for System 2 to begin with instead, each with the delegate that does it (`Cascode.Tier.System2`, `:delegates`):

      {Cascode.Tier.Skills, dirs: ["skills/look-up"], implementations: %{...}, starts: %{"lookup" => "reader"}}

  The tier then abstains and says so (`"start"`, in the decision's `tried`), and System 2 starts that delegate with the
  message as its brief before the model's first turn. The model gets the report with the message. With
  `{"reader", :answer}` the report is the answer, and the model is asked only when the delegate failed. Either way the
  model keeps every tool it had. An action that is not named here is the decision, as ever, so where the tree should leave
  a message to the model, it abstains.

  `init/2` loads the folders (`Cascode.Skill`) and compiles their triggers and fast-paths. A stale skill, or a folder
  that is not a v0.2 skill, is left out with a logged warning: its inputs go on to the next tier, and the other skills
  keep running. A skill with no fast-path has nothing to decide with and is passed over. When two skills apply at the
  same priority, neither decides.

  An answer names the skill and its version in the ledger: `"by" => %{"skill" => name, "sha256" => manifest hash}`,
  and `"asked"` when it asked: what each said, its scores and its time. An abstention that asked says so too.

  What a decision says may have been stopped, because its checks no longer bear it out (`Cascode.Decision.Check`). It is
  not sure then, with the `"reason"` `"stopped"` and what it would have said under `"stopped"`. That is all of the checks
  that comes here.
  """
  @behaviour Cascode.Tier

  alias Cascode.{Decision, FastPath, Ledger, Skill, Triggers}
  require Logger

  @impl true
  def init(opts, _taught) do
    implementations = Keyword.get(opts, :implementations, %{})
    starts = Map.new(Keyword.get(opts, :starts, %{}), &start!/1)

    skills =
      opts
      |> Cascode.Options.fetch!(:dirs)
      |> Enum.flat_map(&live/1)
      |> Enum.filter(&(&1.fast_path && filled?(&1, implementations)))

    names = Enum.map(skills, & &1.name)
    names == Enum.uniq(names) || raise ArgumentError, "two skills have one name: #{inspect(names -- Enum.uniq(names))}"

    {:ok,
     %{
       starts: starts,
       index: Triggers.index(for s <- skills, do: {s.name, s.triggers}),
       skills:
         Map.new(skills, fn s ->
           decisions =
             for {name, _} <- FastPath.asks(s.fast_path), into: %{}, do: {name, decision(s, name, implementations)}

           {s.name, {FastPath.compile(s.fast_path), decisions, %{"skill" => s.name, "sha256" => s.sha256}}}
         end)
     }}
  end

  @doc "What its skills ask, `[{name, decision}]`."
  def decisions(%{skills: skills}), do: for({_, {_, decisions, _}} <- skills, op <- decisions, do: op)

  @impl true
  def decide(input, state), do: decide_with(input, state, fn _ -> false end)

  @impl true
  def decide(input, state, ledger), do: {decide_with(input, state, &Ledger.stopped?(ledger, &1)), ledger}

  defp decide_with(input, %{index: index, skills: skills, starts: starts}, stopped?) do
    with {:ok, name} <- Triggers.match(index, input),
         {fast_path, decisions, by} = Map.fetch!(skills, name) do
      step = FastPath.decide(fast_path, input)

      {answer, asked} = FastPath.finish(step, &ask(Map.fetch!(decisions, &1), input, stopped?))
      by = if asked == [], do: by, else: Map.put(by, "asked", asked)

      case answer do
        :abstain when asked == [] -> :abstain
        :abstain -> {:abstain, by}
        {:answer, action, _} when is_map_key(starts, action) -> {:abstain, Map.put(by, "start", starts[action])}
        {:answer, action, confidence} -> {:answer, action, confidence, by}
      end
    else
      _ -> :abstain
    end
  end

  defp start!({action, agent}) when is_binary(action) and is_binary(agent),
    do: {action, %{"action" => action, "agent" => agent}}

  defp start!({action, {agent, :answer}}) when is_binary(action) and is_binary(agent),
    do: {action, %{"action" => action, "agent" => agent, "answer" => true}}

  defp start!(other), do: raise(ArgumentError, ":starts is %{action => agent or {agent, :answer}}: #{inspect(other)}")

  defp ask(decision, input, stopped?) do
    {said, record} = Decision.ask(decision, input)

    if said != nil and stopped?.({decision.name, decision.by, said}),
      do: {nil, Map.merge(record, %{"said" => nil, "reason" => "stopped", "stopped" => said})},
      else: {said, record}
  end

  defp decision(skill, name, implementations), do: Decision.new!(name, skill.decisions[name], implementations[name])

  defp filled?(skill, implementations) do
    empty = for {name, _} <- FastPath.asks(skill.fast_path), not is_map_key(implementations, name), uniq: true, do: name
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
