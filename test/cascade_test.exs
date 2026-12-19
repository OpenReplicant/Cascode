defmodule Cascode.CascadeTest do
  use ExUnit.Case, async: true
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
      {Cascode.TestTier, []},
      {Cascode.Tier.Abstain, []}
    ]
  end

  defp loop(dir, tiers \\ tiers()), do: Cascode.new(ledger_path: Path.join(dir, "ledger.jsonl"), tiers: tiers)

  test "an input resolves at the first tier that answers, and abstains when none does", %{tmp_dir: dir} do
    {:ok, l} = loop(dir)
    {d1, l} = Cascode.decide(l, %{"intent" => "greet"})
    assert %{"tier" => "rule_match", "action" => "say_hello", "confidence" => 0.99, "seq" => 1} = d1
    {d2, l} = Cascode.decide(l, %{"skill" => "refund"})
    assert %{"tier" => "test_tier", "action" => "run:refund"} = d2
    {d3, l} = Cascode.decide(l, %{"intent" => "both", "skill" => "refund"})
    assert d3["tier"] == "rule_match"
    {d4, _} = Cascode.decide(l, %{"intent" => "new"})
    assert %{"tier" => "abstain", "action" => nil, "confidence" => nil} = d4
  end

  test "what is taught, the exact cache answers next time, capped at 0.85", %{tmp_dir: dir} do
    {:ok, l} = loop(dir)
    input = %{"intent" => "new"}
    {%{"tier" => "abstain"}, l} = Cascode.decide(l, input)
    {:ok, l} = Cascode.teach(l, input, %{"action" => "ask", "confidence" => 0.95}, "system2")
    {d, l} = Cascode.decide(l, input)
    assert %{"tier" => "exact_cache", "action" => "ask", "confidence" => 0.85} = d
    # a source the cache does not trust teaches it nothing
    {:ok, l} = Cascode.teach(l, %{"intent" => "other"}, %{"action" => "x"}, "system1")
    {%{"tier" => "abstain"}, _} = Cascode.decide(l, %{"intent" => "other"})
  end

  test "the ledger holds every decision, what was taught and every outcome, chained", %{tmp_dir: dir} do
    {:ok, l} = loop(dir)
    {%{"seq" => seq}, l} = Cascode.decide(l, %{"intent" => "greet"})
    {:ok, l} = Cascode.teach(l, %{"q" => 1}, %{"action" => "a", "confidence" => 0.5}, "person")
    {:ok, l} = Cascode.outcome(l, seq, %{"result" => "sent"})
    Cascode.close(l)

    path = Path.join(dir, "ledger.jsonl")
    assert {:ok, 3} = Ledger.verify(path)

    assert [
             %{"entry" => %{"kind" => "decision", "tier" => "rule_match"}},
             %{"entry" => %{"kind" => "taught", "source" => "person", "answer" => %{"action" => "a"}}},
             %{"entry" => %{"kind" => "outcome", "decision" => ^seq, "outcome" => %{"result" => "sent"}}}
           ] = Ledger.read(path)
  end

  test "outcomes never reach a tier", %{tmp_dir: dir} do
    {:ok, l} = loop(dir)
    {%{"seq" => seq}, l} = Cascode.decide(l, %{"intent" => "new"})
    {:ok, l} = Cascode.outcome(l, seq, %{"action" => "ask", "right" => true})
    {%{"tier" => "abstain"}, l} = Cascode.decide(l, %{"intent" => "new"})
    Cascode.close(l)
    {:ok, l} = loop(dir)
    assert {%{"tier" => "abstain"}, _} = Cascode.decide(l, %{"intent" => "new"})
  end

  test "a module that is not a tier is refused", %{tmp_dir: dir} do
    assert_raise ArgumentError, fn -> loop(dir, [{String, []}]) end
  end
end
