defmodule Cascode.RestartTest do
  @moduledoc """
  Build step 2's check: killing any child restarts it without losing ledger entries.
  """
  use ExUnit.Case, async: false
  import Cascode.TestHelpers
  alias Cascode.{Cell, Ledger, Placement}

  # every supervised process in the tree, by its registered name
  @children [
    Cascode.Ledger,
    Cascode.Observe,
    Cascode.Match,
    Cascode.Tiers,
    Cascode.Tier.ExactCache,
    Cascode.Tier.RuleMatch,
    Cascode.Tier.NearestCase,
    Cascode.Tier.Abstain,
    Cascode.System2,
    Cascode.Placement.Local,
    Cascode.Registry,
    Cascode.CellSupervisor
  ]

  test "the tree has the children the plan names, and each is named here" do
    top = for {id, _, _, _} <- Supervisor.which_children(Cascode.Supervisor), do: id

    for id <- [Cascode.Ledger, Cascode.Observe, Cascode.Match, Cascode.Tiers, Cascode.System2, Cascode.Placement.Local] do
      assert id in top
    end

    for {id, pid, _, _} <- Supervisor.which_children(Cascode.Supervisor), is_pid(pid) do
      assert id in @children
    end
  end

  test "killing any child restarts it without losing ledger entries" do
    cell = {:cell, :restart_check}
    {:ok, _} = Cell.start(cell, Cascode.TestCell, 0)

    for child <- @children do
      situation = %{"case" => "restart #{inspect(child)}"}
      {:ok, %{"seq" => seq}} = Cascode.decide(situation)
      before = Ledger.entries()
      assert List.last(before)["seq"] == seq

      new = kill_and_wait(child)
      assert is_pid(new), "#{inspect(child)} did not come back"

      # every acknowledged entry is still there, and the sequence carries on from it
      after_kill = eventually(fn -> Ledger.entries() end)
      assert Enum.take(after_kill, length(before)) == before, "#{inspect(child)}: entries lost"
      assert {:ok, next} = eventually(fn -> Ledger.append(%{"kind" => "probe", "after" => inspect(child)}) end)
      assert next == length(after_kill) + 1

      # the cascade still decides, and what System 2 taught the exact cache was not forgotten
      assert {:ok, %{"tier" => "exact_cache"}} = eventually(fn -> Cascode.decide(situation) end)

      # placed cells come back by name
      assert eventually(fn -> Cell.request(cell, :count) == 0 end)
    end

    Placement.stop(cell)
  end

  test "a line torn by a crash mid-write is skipped and never merges with the next one" do
    {:ok, _} = Ledger.append(%{"kind" => "before-tear"})
    before = Ledger.entries()
    File.write!(Ledger.path(), ~s({"seq": 99999, "entry": {"kind": "to), [:append])
    kill_and_wait(Cascode.Ledger)
    assert Ledger.entries() == before
    {:ok, seq} = Ledger.append(%{"kind" => "after-tear"})
    assert seq == List.last(before)["seq"] + 1
    assert List.last(Ledger.entries())["entry"] == %{"kind" => "after-tear"}
  end
end
