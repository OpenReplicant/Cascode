defmodule Cascode.Tier.DeciderTest do
  use ExUnit.Case, async: true
  alias Cascode.{Environment, Session}

  defp env(levels),
    do: %{
      "name" => "decider#{System.unique_integer([:positive])}",
      "senses" => %{"eyes" => %{"from" => "post", "types" => %{"look" => %{}}}},
      "actions" => %{"move" => %{"do" => "reply"}},
      "levels" => levels
    }

  defp ask(run, data, rules \\ []) do
    env = env([%{"level" => "rules", "rules" => rules}, %{"level" => "decider", "decider" => "pilot"}])
    start_supervised!({Environment, from: env, ledger: :memory, deciders: %{"pilot" => run}}, id: env["name"])
    session = Environment.session(env["name"])
    {:ok, id} = Session.event(session, %{"type" => "look", "source" => "eyes", "data" => data})
    {session, Session.await(session, id)}
  end

  test "it answers what the rules before it do not" do
    rule = %{"when" => %{"field" => "data.gap", "lt" => 5}, "action" => "jump", "confidence" => 1.0}
    pilot = fn %{"data" => %{"gap" => gap}} -> {:ok, "right #{gap}", 0.8} end
    {session, turn} = ask(pilot, %{"gap" => 9}, [rule])
    assert {turn.reply, turn.tier, turn.confidence} == {"right 9", "decider", 0.8}
    {:ok, id} = Session.event(session, %{"type" => "look", "source" => "eyes", "data" => %{"gap" => 3}})
    assert Session.await(session, id).reply == "jump"
  end

  test "one that fails, or answers with something else, abstains and says why" do
    for {run, why} <- [
          {fn _ -> raise "no" end, "it failed: RuntimeError"},
          {fn _ -> exit(:gone) end, "it did not answer"},
          {fn _ -> :left end, "it returned no action"},
          {fn _ -> :abstain end, nil}
        ] do
      {session, turn} = ask(run, %{})
      assert turn.reply == nil
      line = Session.entry(session, turn.decision)
      assert line["by"]["reason"] == why
    end
  end

  test "a name that nothing was given for is wrong" do
    env = env([%{"level" => "decider", "decider" => "pilot"}])
    assert {:error, why} = Environment.load(from: env)
    assert why =~ "levels.0.decider: nothing was given at the start under this name"
  end
end
