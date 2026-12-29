defmodule Cascode do
  @moduledoc """
  Cascode is the cascading agent loop: it takes one input and returns a decision.

  The input goes down the tiers in order (exact cache, rule match, nearest case, abstain by default); each answers
  with an action and a confidence, or abstains. The first answer is the decision; when every tier abstains, the
  decision is `"tier" => "abstain"` with no action. `Cascode.Tier.System2`, given last, asks an LLM agent instead. Every
  decision, every answer taught to the tiers and every outcome is appended to the ledger (`Cascode.Ledger`).

  The loop is a value, so whatever runs it (a cell, a test, a script) holds it and supervises it; `Cascode.Session` runs
  one for a conversation. Only its ledger is a process, so that several may write to it:

      {:ok, loop} = Cascode.new(ledger_path: "var/ledger.jsonl",
                                tiers: [{Cascode.Tier.ExactCache, []}, {Cascode.Tier.RuleMatch, rules: rules}])
      {decision, loop} = Cascode.decide(loop, %{"text" => "refund order 7"})
      decision["tier"]       # "exact_cache", "rule_match", "nearest_case" or "abstain"
      {:ok, loop} = Cascode.teach(loop, input, %{"action" => "refund", "confidence" => 0.9}, "system2")
      {:ok, loop} = Cascode.outcome(loop, decision["seq"], %{"result" => "done"})

  Ledger entries:

  - `decision`: `input`, `tier`, `action`, `confidence`, and `by` when the tier says what in it answered (a skill and
    its version; a run and what it took) or, when every tier abstained, why one did; `tried`, what every level asked
    said, in order (its `tier`, its `action` and `confidence` if it answered, or `blocked`, and what its decisions
    said, `asked`, and what it left System 2 to start, `start`); the loop's `version`;
    `lit`, what was active when it was made (`Cascode.Now`: each thing's `id`, `name`, `type` and `activation`);
    and `event`, the number of the entry `event` it was about. `tried` and `version` are there so that what
    another policy would have done can be worked out later; no level reads them, except that System 2 starts what `start` names;
  - `run`, `step`, `gap`, `run_end` and `candidate`: what the System 2 tier did before its decision
    (`Cascode.System2.Run`, `Cascode.Tier.System2`);
  - `taught`: `input`, `answer` (`action`, `confidence`) and `source` (`"system2"` or `"person"`), which tiers that
    learn take in, now and whenever a loop opens the ledger again;
  - `blocked`: the `event` at which a hook said no, and the `reason` (`Cascode.Hooks`);
  - `check`, `stopped` and `resumed`: what a judge said later of a decision's answer, and that a decision may no longer
    say something, or may again (`Cascode.Decision.Check`);
  - `event`: an `event` as a session took it, before anything is decided; of an environment's own action also `after`, the
    decision it came of, `chain`, how many actions led to it one after the other, and `noted`, why no level is asked about it;
    `dropped`: an `event`, by its number, that is not decided, and `why`; `settings`: what a person set (`Cascode.Session`);
  - `action`: something is about to be done `after` a decision, by its number; the event that says what came of it follows
    (`Cascode.Environment.Actions`);
  - `conversation` and `permission`: a conversation begins, and a person's word on a call (`Cascode.Session`);
  - with System 2's `:labels`: `label` (a person marked the conversation), `private` (something private came into a run
    that was not) and `sent` (what left this machine, `sent/1`);
  - `untrusted`: text by strangers came into a run (`run`, `from`); a decision's `by` then names from where, under `untrusted` (`Cascode.System2.Guard`);
  - `outcome`: `decision` (its seq) and `outcome`, what came of a decision, with the `source` that says so (a session writes
    one of its own for each: `Cascode.Session.Outcome`). No tier reads outcomes: reward, labels
    and expectations never reach a decision.
  """

  alias Cascode.{Hooks, Ledger, Tier, Trace}

  @enforce_keys [:ledger, :tiers]
  # its tiers hold the keys of a gateway, and a report of a crash inspects what it was given
  @derive {Inspect, only: [:ledger, :version]}
  defstruct [:ledger, :tiers, :version, hooks: []]

  @type t :: %__MODULE__{ledger: Ledger.t(), tiers: [{module, term}], hooks: Hooks.t(), version: String.t() | nil}

  @default_tiers [{Cascode.Tier.ExactCache, []}, {Cascode.Tier.RuleMatch, rules: []}, {Cascode.Tier.Abstain, []}]

  @doc """
  Opens a loop on a ledger file. Options: `:ledger_path` (required) and `:tiers` (`[{module, opts}]`, in order;
  default exact cache, rule match, abstain; `Cascode.Tier.NearestCase` joins when given an embedder,
  `Cascode.Tier.Skills` when given skill folders and `Cascode.Tier.System2` when given a gateway and a model). Each tier starts from what the ledger says was taught, so a loop
  opened again after a crash carries on where it was. `:hooks` (`Cascode.Hooks`) watch the loop or say no; every tier is
  given them among its options. `:version` names the policy (the configuration, prompt, thresholds and models in force,
  such as a hash of them); every decision records it, so that a slow change can be laid against when each came in.
  """
  @spec new(keyword) :: {:ok, t} | {:error, term}
  def new(opts) do
    path = Cascode.Options.fetch!(opts, :ledger_path)
    hooks = opts |> Keyword.get(:hooks, []) |> Hooks.check!()

    taught =
      for %{"entry" => %{"kind" => "taught"} = e} <- Ledger.read(path), do: {e["input"], e["answer"], e["source"]}

    # before the ledger is opened: options that a tier refuses leave nothing open
    tiers =
      for {module, tier_opts} <- Keyword.get(opts, :tiers, @default_tiers) do
        Code.ensure_loaded!(module)

        Enum.any?([2, 3, 4], &function_exported?(module, :decide, &1)) ||
          raise ArgumentError, "#{inspect(module)} is not a Cascode.Tier"

        {:ok, state} = module.init(with_hooks(tier_opts, hooks), taught)
        {module, state}
      end

    with {:ok, ledger} <- Ledger.open(path),
         do: {:ok, %__MODULE__{ledger: ledger, tiers: tiers, hooks: hooks, version: opts[:version]}}
  end

  # a tier's options are its own affair; one that takes a keyword list is told of the hooks
  defp with_hooks(opts, hooks), do: if(Keyword.keyword?(opts), do: Keyword.put(opts, :hooks, hooks), else: opts)

  @doc """
  Decides one input (a JSON-shaped map with string keys) and records the decision; returns it with its `"seq"`.

  The decision records, besides the answer, what every level asked said (`"tried"`) and the loop's `"version"`. Options:

  - `event:`, the ledger number of the event the input came from (an entry `event`), recorded with the decision;
  - `lit:`, what is active now (`Cascode.Now.record/1`), recorded with the decision. It is not part of the input;
  - `trace:`, where its trace goes on from (`Cascode.Trace.from/1` of the event);
  - `pass: true`: when no level answers, record nothing and return `{:pass, tried}`, for other levels to go on from;
  - `tried:`, what the levels before these said, when this goes on from a pass: the input is not offered again to the
    `UserPromptSubmit` hooks, and the decision records all of it.
  """
  @spec decide(t, map, keyword) :: {map, t} | {:pass, list}
  def decide(%__MODULE__{} = loop, input, opts \\ []) when is_map(input) do
    hooks = Trace.open(loop.hooks, "decide", %{"cascode.event" => opts[:event]}, from: opts[:trace])
    none = {"abstain", nil, nil, nil}
    before = opts[:tried]

    submitted =
      if before, do: {:ok, loop.ledger}, else: guard(loop.hooks, "UserPromptSubmit", %{"input" => input}, loop.ledger)

    {{tier, action, confidence, by}, ledger, tried} =
      case submitted do
        {:ok, ledger} ->
          Enum.reduce_while(loop.tiers, {none, ledger, Enum.reverse(before || [])}, &next(&1, &2, input, hooks))

        {{:block, reason}, ledger} ->
          {put_elem(none, 3, %{"reason" => "blocked: " <> reason}), ledger, :blocked}
      end

    tried = if tried == :blocked, do: [], else: Enum.reverse(tried)

    if opts[:pass] && action == nil && submitted |> elem(0) == :ok do
      Trace.close(hooks, %{"cascode.tier" => "pass"})
      {:pass, tried}
    else
      entry = %{"kind" => "decision", "input" => input, "tier" => tier, "action" => action, "confidence" => confidence}
      more = %{"by" => by, "event" => opts[:event], "lit" => opts[:lit], "version" => loop.version, "tried" => tried}
      entry = Map.merge(entry, for({k, v} when v not in [nil, []] <- more, into: %{}, do: {k, v}))
      {:ok, seq, ledger} = Ledger.append(ledger, entry)
      decision = Map.put(entry, "seq", seq)
      Hooks.tell(loop.hooks, "PostDecision", decision)
      Trace.close(hooks, %{"cascode.decision" => seq, "cascode.tier" => tier, "cascode.confidence" => confidence})
      {decision, %{loop | ledger: ledger}}
    end
  end

  @doc """
  What the levels before System 2 would say to an input, each of them, also after one that answers; nothing is written and
  nothing is done. As a decision's `"tried"`, with what in the level gave the answer as `"by"`. A level that writes to the
  ledger as it decides, System 2 above all, is not asked: `"asked" => false`. No hook is told, so what a hook would refuse is
  not known here. A decision of a skill, or an embedder, is asked, whatever that costs.
  """
  @spec preview(t, map) :: [map]
  def preview(%__MODULE__{} = loop, input) when is_map(input) do
    for {module, state} <- loop.tiers do
      about = %{"tier" => Tier.name(module)}

      answer =
        cond do
          # it only reads the ledger
          module == Tier.Skills -> input |> module.decide(state, loop.ledger) |> elem(0)
          function_exported?(module, :decide, 2) -> module.decide(input, state)
          true -> nil
        end

      case answer do
        nil ->
          Map.put(about, "asked", false)

        {:answer, action, confidence} ->
          Map.merge(about, %{"action" => action, "confidence" => confidence})

        {:answer, action, confidence, by} ->
          Map.merge(about, %{"action" => action, "confidence" => confidence, "by" => by})

        {:abstain, by} ->
          Map.put(about, "by", by)

        :abstain ->
          about
      end
    end
  end

  defp next({module, state}, {none, ledger, tried}, input, hooks) do
    name = Tier.name(module)
    about = %{"input" => input, "tier" => name}

    with {:ok, ledger} <- guard(hooks, "PreTier", about, ledger) do
      hooks = Trace.open(hooks, "tier #{name}", %{"cascode.tier" => name})
      Trace.here(hooks)
      {answer, ledger} = ask(module, input, state, ledger, Enum.reverse(tried))

      {action, confidence, by} =
        case answer do
          {:answer, action, confidence} -> {action, confidence, nil}
          {:answer, action, confidence, by} -> {action, confidence, by}
          {:abstain, by} -> {nil, nil, by}
          :abstain -> {nil, nil, nil}
        end

      Trace.close(hooks, %{"cascode.answered" => action != nil, "cascode.confidence" => confidence})

      Hooks.tell(
        hooks,
        "PostTier",
        Map.merge(about, %{"action" => action, "confidence" => confidence, "by" => by})
      )

      offered =
        if action, do: %{"tier" => name, "action" => action, "confidence" => confidence}, else: %{"tier" => name}

      # kept here too, since a later level may answer: what a decision said then lies beside what was right
      offered = Map.merge(offered, Map.take(by || %{}, ["asked", "start"]))
      tried = [offered | tried]

      cond do
        action != nil -> {:halt, {{name, action, confidence, by}, ledger, tried}}
        by != nil -> {:cont, {put_elem(none, 3, by), ledger, tried}}
        true -> {:cont, {none, ledger, tried}}
      end
    else
      {{:block, _}, ledger} -> {:cont, {none, ledger, [%{"tier" => name, "blocked" => true} | tried]}}
    end
  end

  defp guard(hooks, event, about, ledger) do
    with {:block, reason} = block <- Hooks.guard(hooks, event, about) do
      entry = Map.merge(Hooks.blocked(event, reason), Map.take(about, ["tier"]))
      {:ok, _, ledger} = Ledger.append(ledger, entry)
      {block, ledger}
    else
      :ok -> {:ok, ledger}
    end
  end

  # a tier that records what it does on the way takes the ledger and gives it back
  defp ask(module, input, state, ledger, tried) do
    cond do
      function_exported?(module, :decide, 4) -> module.decide(input, state, ledger, tried)
      function_exported?(module, :decide, 3) -> module.decide(input, state, ledger)
      true -> {module.decide(input, state), ledger}
    end
  end

  @doc """
  Teaches the tiers an answer to an input (`%{"action" => a, "confidence" => c}`) from `source` (`"system2"` or
  `"person"`): records it, then passes it to every tier that learns. A tier keeps only the sources it trusts.
  `decision:` says which decision it puts right, for the hooks.
  """
  @spec teach(t, map, map, String.t(), keyword) :: {:ok, t}
  def teach(%__MODULE__{} = loop, input, %{"action" => a} = answer, source, opts \\ [])
      when is_binary(a) and is_binary(source) do
    answer = Map.take(answer, ["action", "confidence"])
    entry = %{"kind" => "taught", "input" => input, "answer" => answer, "source" => source}
    {:ok, _, ledger} = Ledger.append(loop.ledger, entry)

    tiers =
      for {module, state} <- loop.tiers do
        if function_exported?(module, :learn, 4) do
          {:ok, state} = module.learn(input, answer, source, state)
          {module, state}
        else
          {module, state}
        end
      end

    about = %{"input" => input, "answer" => answer, "source" => source, "decision" => opts[:decision]}
    Hooks.tell(loop.hooks, "PostTeach", about)
    {:ok, %{loop | ledger: ledger, tiers: tiers}}
  end

  @doc "Records what came of decision `seq`. Outcomes are for whoever measures the loop; a tier sees them only by System 2's option `:outcomes`."
  @spec outcome(t, pos_integer, map) :: {:ok, t}
  def outcome(%__MODULE__{} = loop, seq, outcome) when is_integer(seq) and is_map(outcome) do
    about = %{"decision" => seq, "outcome" => outcome}
    {:ok, _, ledger} = Ledger.append(loop.ledger, Map.put(about, "kind", "outcome"))
    Hooks.tell(loop.hooks, "PostOutcome", about)
    {:ok, %{loop | ledger: ledger}}
  end

  @doc """
  Interrupts the decision that the process `pid` is making: its System 2 run ends at once, in the middle of a reply or a
  tool, with the reason `"interrupted"`, so the tier abstains and `decide/2` returns. What the run had done stays in the
  ledger. The other tiers are too quick to interrupt. A process that is not deciding gets the message
  `{:cascode, :interrupt, heard}`, which it must drop, as a GenServer does, or its next run ends with it.
  """
  @spec interrupt(pid, String.t() | nil) :: :ok
  def interrupt(pid, heard \\ nil) when is_pid(pid) and (is_binary(heard) or heard == nil) do
    send(pid, {:cascode, :interrupt, heard})
    :ok
  end

  @doc "Gives what System 2 is working on in `pid` one more message, which it reads before its next turn. Only Cascode's own loop does."
  @spec add(pid, String.t()) :: :ok
  def add(pid, text) when is_pid(pid) and is_binary(text), do: to_run(pid, {:add, text})

  @doc """
  Holds what System 2 is working on in `pid`: no more of its reply is shown, and no tool runs, until `go_on/1`. Nothing is lost and the
  time does not count. A tool that runs already goes on, and so does a model that is writing: only what it writes waits.
  """
  @spec hold(pid) :: :ok
  def hold(pid) when is_pid(pid), do: to_run(pid, :hold)

  @doc "Lets it go on."
  @spec go_on(pid) :: :ok
  def go_on(pid) when is_pid(pid), do: to_run(pid, :go_on)

  defp to_run(pid, message) do
    send(pid, {:cascode, :run, message})
    :ok
  end

  @doc """
  What left this machine, oldest first, from a ledger file (System 2's `:labels`): each `seq`, `at`, `to` (a sub-agent,
  a tool, or `"system2"`), `model` (of a run), `brief` (the text, or a tool's arguments), `run`, and `read`, the tools
  and what they were asked: of a run that went out, all it read; of a tool's call, what its run had read before it.
  """
  @spec sent(Path.t()) :: [map]
  def sent(path) do
    lines = Ledger.read(path)

    for %{"seq" => seq, "at" => at, "entry" => %{"kind" => "sent", "run" => run} = e} <- lines do
      read =
        for %{"seq" => n, "entry" => %{"kind" => "step", "step" => step, "run" => ^run} = s} <- lines,
            step in ["tool", "backend_tool"],
            e["model"] != nil or n < seq,
            do: %{"tool" => s["tool"], "arguments" => s["arguments"]}

      about = %{"seq" => seq, "at" => at, "read" => read}
      Map.merge(about, Map.take(e, ["to", "model", "brief", "run"]))
    end
  end

  @doc "Closes the loop's ledger."
  def close(%__MODULE__{ledger: ledger}), do: Ledger.close(ledger)
end
