defmodule Cascode.CascadeTest do
  use ExUnit.Case, async: true
  import Cascode.TestHelpers
  alias Cascode.Ledger

  @moduletag :tmp_dir

  @rules [
    %{"when" => %{"field" => "intent", "eq" => "greet"}, "action" => "say_hello", "confidence" => 0.99},
    %{"when" => %{"field" => "intent", "eq" => "both"}, "action" => "rule_wins", "confidence" => 0.7}
  ]

  defp tiers do
    [
      {Cascode.Tier.ExactCache, []},
      {Cascode.Tier.RuleMatch, rules: @rules},
      {Cascode.Tier.NearestCase, []},
      {Cascode.TestTier, []},
      {Cascode.Tier.Skills, []}
    ]
  end

  defp s2(reply), do: {Cascode.System2.Scripted, reply: reply}

  test "a scripted input resolves at the right tier", %{tmp_dir: dir} do
    c = start_cascode(dir, tiers: tiers(), system2: s2(%{"action" => "ask", "confidence" => 0.6}))

    assert {:ok, %{"tier" => "rule_match", "action" => "say_hello", "confidence" => 0.99}} =
             Cascode.decide(c, %{"intent" => "greet"})

    assert {:ok, %{"tier" => "test_tier", "action" => "run:refund"}} = Cascode.decide(c, %{"skill" => "refund"})
    # the earlier tier wins when two would answer
    assert {:ok, %{"tier" => "rule_match"}} = Cascode.decide(c, %{"intent" => "both", "skill" => "refund"})
    # nothing answers: System 2 does, and the exact cache answers it the next time, capped at 0.85
    assert {:ok, %{"tier" => "system2", "action" => "ask", "confidence" => 0.6}} =
             Cascode.decide(c, %{"intent" => "new"})

    assert {:ok, %{"tier" => "exact_cache", "action" => "ask", "confidence" => 0.85}} =
             Cascode.decide(c, %{"intent" => "new"})
  end

  test "an abstain reaches the System 2 stub with the tools and the prepared context", %{tmp_dir: dir} do
    test = self()

    reply = fn request ->
      send(test, {:request, request})
      %{"action" => "look_it_up", "steps" => [%{"tool" => "recall", "args" => %{"query" => "order 7"}}]}
    end

    c = start_cascode(dir, system2: s2(reply), context_manager: Cascode.TestContext)
    input = %{"text" => "where is order 7"}
    assert {:ok, %{"tier" => "system2", "seq" => seq}} = Cascode.decide(c, input)

    assert_received {:request, %{input: ^input, tools: tools, context: [%{"role" => "scratchpad"}]}}
    assert Enum.map(tools, & &1.name) == ~w(recall note read delegate ledger file_gap find_tools)

    # the decision, then the skill candidate pointing to it
    assert [
             %{"seq" => ^seq, "entry" => %{"kind" => "decision", "input" => ^input, "action" => "look_it_up"}},
             %{"entry" => %{"kind" => "skill_candidate", "decision" => ^seq, "steps" => [%{"tool" => "recall"}]}}
           ] = Ledger.entries(c)
  end

  test "System 1 answers are not skill candidates", %{tmp_dir: dir} do
    c = start_cascode(dir, tiers: tiers())
    {:ok, _} = Cascode.decide(c, %{"intent" => "greet"})
    assert [%{"entry" => %{"kind" => "decision"}}] = Ledger.entries(c)
  end

  @tag :capture_log
  test "when System 2 cannot answer, that is recorded and returned, and the wrapper keeps running", %{tmp_dir: dir} do
    c = start_cascode(dir, system2_timeout_ms: 200)
    wrapper = Process.whereis(Cascode.System2.name(c))
    assert {:error, :no_backend} = Cascode.decide(c, %{"n" => 1})

    for {reply, error} <- [
          {fn _ -> raise "boom" end, :crashed},
          {fn _ -> Process.sleep(:infinity) end, :timeout},
          {%{"no_action" => 1}, :bad_reply}
        ] do
      :persistent_term.put({Cascode.Config, c}, %{Cascode.Config.get(c) | system2: s2(reply)})
      assert {:error, got} = Cascode.decide(c, %{"n" => 2})
      assert got == error or elem(got, 0) == error
    end

    assert Process.whereis(Cascode.System2.name(c)) == wrapper
    assert Ledger.entries(c) |> Enum.map(& &1["entry"]["kind"]) |> Enum.uniq() == ["no_decision"]
  end

  test "a tier that is down counts as abstaining", %{tmp_dir: dir} do
    c = start_cascode(dir, tiers: tiers(), system2: s2(%{"action" => "ask"}))
    :ok = Supervisor.terminate_child(c, Cascode.Tier.server_name(c, Cascode.Tier.RuleMatch))
    assert {:ok, %{"tier" => "system2"}} = Cascode.decide(c, %{"intent" => "greet"})
    {:ok, _} = Supervisor.restart_child(c, Cascode.Tier.server_name(c, Cascode.Tier.RuleMatch))
    # the exact cache learnt the answer meanwhile, and comes first
    assert {:ok, %{"tier" => "exact_cache"}} = Cascode.decide(c, %{"intent" => "greet"})
  end

  test "whoever watches the loop is told every decision", %{tmp_dir: dir} do
    test = self()
    c = start_cascode(dir, system2: s2(%{"action" => "ask"}), notify: &send(test, {:decided, &1}))
    {:ok, _} = Cascode.decide(c, %{"x" => 1})
    assert_received {:decided, %{"kind" => "decision", "tier" => "system2", "seq" => 1}}
  end

  test "instances are separate", %{tmp_dir: dir} do
    a = start_cascode(Path.join(dir, "a"), system2: s2(%{"action" => "from_a"}))
    b = start_cascode(Path.join(dir, "b"), system2: s2(%{"action" => "from_b"}))
    assert {:ok, %{"action" => "from_a"}} = Cascode.decide(a, %{"x" => 1})
    assert {:ok, %{"action" => "from_b"}} = Cascode.decide(b, %{"x" => 1})
    assert Ledger.count(a) == 2 and Ledger.count(b) == 2
  end

  test "a tier that is not a tier is refused at start" do
    assert_raise ArgumentError, fn -> Cascode.Config.new(ledger_path: "x", tiers: [{String, []}]) end
  end
end
