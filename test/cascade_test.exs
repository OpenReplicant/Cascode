defmodule Cascode.CascadeTest do
  use ExUnit.Case, async: false
  import Cascode.TestHelpers

  setup do
    env = Application.get_env(:cascode, :system2)
    on_exit(fn -> Application.put_env(:cascode, :system2, env) end)
    :ok
  end

  defp situation, do: %{"case" => "cascade-#{System.unique_integer([:positive])}", "text" => "refund order 7"}

  test "System 2 answers what the tiers abstain on, and the exact cache answers it the next time" do
    s = situation()
    assert {:ok, %{"tier" => "system2", "action" => "ask", "seq" => seq}} = Cascode.decide(s)
    assert {:ok, %{"tier" => "exact_cache", "action" => "ask", "confidence" => 0.85}} = Cascode.decide(s)

    entry = Enum.find(Cascode.Ledger.entries(), &(&1["seq"] == seq))["entry"]

    assert entry == %{
             "kind" => "decision",
             "situation" => s,
             "tier" => "system2",
             "action" => "ask",
             "confidence" => nil
           }
  end

  test "a System 2 failure is recorded and returned, not raised" do
    Application.put_env(:cascode, :system2, {Cascode.System2.Unconfigured, []})
    s = situation()
    before = Cascode.Ledger.count()
    assert {:error, :no_backend} = Cascode.decide(s)
    assert [%{"entry" => %{"kind" => "no_decision", "situation" => ^s}}] = Enum.drop(Cascode.Ledger.entries(), before)
  end

  test "a backend that crashes, hangs or answers badly returns an error and leaves the wrapper running" do
    pid = Process.whereis(Cascode.System2)

    Application.put_env(:cascode, :system2, {Cascode.System2.Scripted, reply: fn _ -> raise "boom" end})
    assert {:error, {:crashed, _}} = Cascode.System2.run(situation())

    Application.put_env(:cascode, :system2, {Cascode.System2.Scripted, reply: fn _ -> Process.sleep(:infinity) end})
    assert {:error, :timeout} = Cascode.System2.run(situation())

    Application.put_env(:cascode, :system2, {Cascode.System2.Scripted, reply: %{"no_action" => 1}})
    assert {:error, {:bad_reply, _}} = Cascode.System2.run(situation())

    assert Process.whereis(Cascode.System2) == pid
  end

  test "a tier that is down counts as abstaining" do
    s = situation()
    {:ok, _} = Cascode.decide(s)
    :ok = Supervisor.terminate_child(Cascode.Tiers, Cascode.Tier.ExactCache)

    try do
      assert {:ok, %{"tier" => "system2"}} = Cascode.decide(s)
    after
      {:ok, _} = Supervisor.restart_child(Cascode.Tiers, Cascode.Tier.ExactCache)
    end

    assert {:ok, %{"tier" => "exact_cache"}} = Cascode.decide(s)
  end

  test "matches on observed events are written to the ledger" do
    env = Application.get_env(:cascode, :triggers, [])
    Application.put_env(:cascode, :triggers, [%{"id" => "slow-cell", "when" => %{"kind" => "test.slow"}}])
    :ok = Cascode.Match.reload()

    try do
      Cascode.Observe.emit(%{"kind" => "test.slow", "cell" => "x"})
      Cascode.Observe.emit(%{"kind" => "test.fast", "cell" => "x"})

      eventually(fn ->
        Enum.any?(Cascode.Ledger.entries(), &(&1["entry"]["trigger"] == "slow-cell"))
      end)

      refute Enum.any?(Cascode.Ledger.entries(), &(&1["entry"]["event"]["kind"] == "test.fast"))
    after
      Application.put_env(:cascode, :triggers, env)
      :ok = Cascode.Match.reload()
    end
  end
end
