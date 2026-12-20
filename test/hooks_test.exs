defmodule Cascode.HooksTest do
  # what watches and what says no, the same with the loop in Elixir and with a scripted agent over ACP
  use ExUnit.Case, async: true, parameterize: [%{backend: Cascode.System2.Loop}, %{backend: Cascode.StubBackend}]

  alias Cascode.{Ledger, StubGateway}
  alias Cascode.Tier.{ExactCache, RuleMatch, System2}

  setup do
    dir = Path.join(System.tmp_dir!(), "hooks-#{System.unique_integer([:positive])}")
    File.mkdir_p!(Path.join(dir, "files"))
    File.write!(Path.join(dir, "files/a.txt"), "the code is 7421\n")
    on_exit(fn -> File.rm_rf!(dir) end)
    %{dir: dir, path: Path.join(dir, "ledger.jsonl")}
  end

  defp decide(ctx, replies, hooks, opts \\ []) do
    {gateway, requests} = StubGateway.start(replies, ctx.backend)

    base = [
      gateway: gateway,
      model: "m",
      local: ["m"],
      workspace: Path.join(ctx.dir, "files"),
      backend: {ctx.backend, []},
      time: 20_000
    ]

    tiers = [{ExactCache, []}, {System2, Keyword.merge(base, opts)}]
    {:ok, loop} = Cascode.new(ledger_path: ctx.path, tiers: tiers, hooks: hooks)
    {decision, loop} = Cascode.decide(loop, %{"text" => "What is the code?"})
    Cascode.close(loop)
    assert {:ok, _} = Ledger.verify(ctx.path)
    {decision, for(%{"entry" => e} <- Ledger.read(ctx.path), do: e), requests.()}
  end

  defp seen do
    receive do
      {:cascode, event} -> [event | seen()]
    after
      0 -> []
    end
  end

  defp blocked(entries), do: for(%{"kind" => "blocked"} = e <- entries, do: {e["event"], e["reason"]})

  test "a watcher is told every stage, in order", ctx do
    {decision, _, [request, _]} =
      decide(ctx, [{"cascode_read", %{"path" => "a.txt"}}, "It is 7421."], [{:all, self()}])

    {texts, events} = Enum.split_with(seen(), &(&1["event"] == "ModelText"))

    # a program writes to itself; Cascode's own loop tells what is written while it is
    if ctx.backend == Cascode.System2.Loop, do: assert([%{"run" => 1, "text" => "It is 7421."}] = texts)

    assert Enum.map(events, & &1["event"]) ==
             ~w(UserPromptSubmit PreTier PostTier PreTier SessionStart PreModelCall PostModelCall PreToolUse PostToolUse
                PreModelCall PostModelCall SessionEnd PostTier PostDecision)

    by = Map.new(events, &{&1["event"], &1})
    assert %{"tier" => "system2", "action" => "reply"} = by["PostTier"]
    assert %{"run" => 1, "private" => true, "task" => "What is the code?"} = by["SessionStart"]
    assert %{"run" => 1, "tool" => "read", "result" => "the code is 7421\n", "ledger" => 3} = by["PostToolUse"]
    assert %{"run" => 1, "reason" => "done", "steps" => 2} = by["SessionEnd"]
    assert Map.delete(by["PostDecision"], "event") == decision

    # the request it is shown is the one that was sent
    shown = Enum.find(events, &(&1["event"] == "PreModelCall"))["request"]
    assert shown["messages"] == request["messages"]
  end

  test "a watcher that is gone changes nothing", ctx do
    {pid, ref} = spawn_monitor(fn -> :ok end)
    assert_receive {:DOWN, ^ref, _, _, _}
    assert {%{"tier" => "system2"}, _, _} = decide(ctx, ["Done."], [{:all, pid}])
  end

  test "a refused tool does not run, and the model is told why", ctx do
    test = self()

    note = fn text ->
      send(test, {:noted, text})
      {:ok, "noted"}
    end

    no = fn e -> if e["tool"] == "note", do: {:block, "read-only here"}, else: :ok end

    {decision, entries, [_, second]} =
      decide(ctx, [{"cascode_note", %{"text" => "x"}}, "I could not."], [{"PreToolUse", no}, {:all, test}], note: note)

    assert decision["by"]["text"] == "I could not."
    refute_received {:noted, _}
    assert blocked(entries) == [{"PreToolUse", "read-only here"}]
    assert Enum.any?(second["messages"], &(&1["role"] == "tool" and &1["content"] =~ "was refused: read-only here"))
    assert Enum.any?(seen(), &match?(%{"event" => "PostToolUseFailure", "tool" => "note"}, &1))
  end

  test "a refused model call never leaves, and ends the run at once", ctx do
    started = System.monotonic_time(:millisecond)
    {decision, entries, requests} = decide(ctx, ["Done."], [{"PreModelCall", fn _ -> {:block, "not now"} end}])
    assert requests == []
    assert decision["tier"] == "abstain"
    # a program says in its own way that it was turned away; the block is in the ledger either way
    if ctx.backend == Cascode.System2.Loop, do: assert(decision["by"]["reason"] =~ "blocked: not now")
    assert blocked(entries) == [{"PreModelCall", "not now"}]
    assert System.monotonic_time(:millisecond) - started < 15_000
  end

  test "a run, or only its sub-agent, can be refused", ctx do
    {decision, entries, requests} = decide(ctx, ["Done."], [{"SessionStart", fn _ -> {:block, "closed"} end}])
    assert %{"tier" => "abstain", "by" => %{"reason" => "blocked: closed", "steps" => 0}} = decision
    assert requests == []
    assert blocked(entries) == [{"SessionStart", "closed"}]

    File.rm!(ctx.path)
    ask = {"cascode_delegate", %{"agent" => "reader", "brief" => "Read a.txt"}}
    no = fn %{"agent" => "reader"} -> {:block, "no helpers"} end
    delegates = %{"reader" => [description: "reads"]}
    {decision, entries, requests} = decide(ctx, [ask, "Alone, then."], [{"SubagentStart", no}], delegates: delegates)
    assert decision["by"]["text"] == "Alone, then."
    assert length(requests) == 2
    assert blocked(entries) == [{"SubagentStart", "no helpers"}]
  end

  test "an input or a tier can be refused; a hook that crashes or answers anything else has refused", ctx do
    rules = [%{"when" => %{"field" => "text", "eq" => "hi"}, "action" => "greet", "confidence" => 0.9}]

    for {event, hook, reason} <- [
          {"UserPromptSubmit", fn _ -> {:block, "no"} end, "no"},
          {"PreTier", fn e -> if e["tier"] == "rule_match", do: {:block, "demoted"}, else: :ok end, "demoted"},
          {"PreTier", fn _ -> raise "oops" end, "a hook crashed"},
          {"PreTier", fn _ -> throw(:oops) end, "a hook crashed"},
          {"PreTier", fn e -> {:change, e} end, "a hook gave no answer"}
        ] do
      File.rm(ctx.path)
      opts = [ledger_path: ctx.path, tiers: [{RuleMatch, rules: rules}]]
      {:ok, loop} = Cascode.new(opts)
      assert {%{"action" => "greet"}, loop} = Cascode.decide(loop, %{"text" => "hi"})
      Cascode.close(loop)
      {:ok, loop} = Cascode.new([hooks: [{event, hook}]] ++ opts)
      assert {%{"tier" => "abstain", "action" => nil}, loop} = Cascode.decide(loop, %{"text" => "hi"})
      Cascode.close(loop)
      assert blocked(for(%{"entry" => e} <- Ledger.read(ctx.path), do: e)) == [{event, reason}]
    end
  end

  test "what came of a decision is told", ctx do
    {:ok, loop} = Cascode.new(ledger_path: ctx.path, hooks: [{"PostOutcome", self()}])
    {decision, loop} = Cascode.decide(loop, %{"text" => "hi"})
    {:ok, loop} = Cascode.outcome(loop, decision["seq"], %{"result" => "good"})
    Cascode.close(loop)
    assert [%{"event" => "PostOutcome", "decision" => 1, "outcome" => %{"result" => "good"}}] = seen()
  end

  defmodule Plain do
    @behaviour Cascode.Tier
    def init(test, _entries), do: {:ok, test}
    def decide(_input, test), do: send(test, {:answer, "done", nil, %{}})
  end

  test "a tier whose options are no keyword list is left as it was, and watched all the same", ctx do
    {:ok, loop} = Cascode.new(ledger_path: ctx.path, tiers: [{Plain, self()}], hooks: [{"PostTier", self()}])
    assert {%{"action" => "done"}, loop} = Cascode.decide(loop, %{"text" => "hi"})
    Cascode.close(loop)
    assert [%{"event" => "PostTier", "action" => "done"}] = seen()
  end

  test "a hook that could never fire, or could not do what it is for, is refused at the start", ctx do
    for hook <- [{"PreToolUze", self()}, {"PostToolUse", fn _ -> :ok end}, {"PreTier", :no}, :no] do
      assert_raise ArgumentError, fn -> Cascode.new(ledger_path: ctx.path, hooks: [hook]) end
    end

    delegates = %{"reader" => [description: "reads", hooks: []]}

    assert_raise ArgumentError, ~r/may not set/, fn ->
      System2.init([gateway: "http://127.0.0.1:1/v1", model: "m", delegates: delegates], [])
    end
  end
end
