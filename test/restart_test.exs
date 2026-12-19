defmodule Cascode.RestartTest do
  @moduledoc "Ledger entries survive a crash of any part of the loop, and of the whole instance."
  use ExUnit.Case, async: true
  import Cascode.TestHelpers
  alias Cascode.Ledger

  @moduletag :tmp_dir

  defp s2, do: {Cascode.System2.Scripted, reply: %{"action" => "ask"}}

  test "killing any process of the loop restarts it without losing ledger entries", %{tmp_dir: dir} do
    c = start_cascode(dir, system2: s2(), restart_intensity: {100, 5})
    processes = for {_, pid, _, _} <- Supervisor.which_children(c), do: pid |> Process.info(:registered_name) |> elem(1)
    assert length(processes) == 6

    for p <- processes do
      input = %{"case" => "kill #{inspect(p)}"}
      {:ok, %{"seq" => seq}} = Cascode.decide(c, input)
      before = Ledger.entries(c)
      assert List.last(before)["seq"] == seq + 1, "the skill candidate follows its decision"

      kill_and_wait(p)

      after_kill = eventually(fn -> Ledger.entries(c) end)
      assert Enum.take(after_kill, length(before)) == before, "#{inspect(p)}: entries lost"
      assert {:ok, %{"tier" => "exact_cache"}} = eventually(fn -> Cascode.decide(c, input) end)
      assert List.last(Ledger.entries(c))["seq"] == length(before) + 1
    end
  end

  test "a whole instance that crashes and starts again keeps its ledger and what the cache learnt", %{tmp_dir: dir} do
    c = start_cascode(dir, system2: s2())
    {:ok, %{"tier" => "system2"}} = Cascode.decide(c, %{"q" => "1"})
    before = Ledger.entries(c)

    pid = Process.whereis(c)
    ref = Process.monitor(pid)
    Process.exit(pid, :kill)
    assert_receive {:DOWN, ^ref, :process, ^pid, :killed}
    # start_supervised restarts it under the test's supervisor
    eventually(fn -> (p = Process.whereis(c)) && p != pid end)

    assert eventually(fn -> Ledger.entries(c) end) == before
    assert {:ok, %{"tier" => "exact_cache"}} = eventually(fn -> Cascode.decide(c, %{"q" => "1"}) end)
    assert Ledger.count(c) == length(before) + 1
  end

  test "a line torn by a crash mid-write is skipped and never merges with the next one", %{tmp_dir: dir} do
    c = start_cascode(dir)
    {:ok, _} = Ledger.append(c, %{"kind" => "before-tear"})
    before = Ledger.entries(c)
    File.write!(Path.join(dir, "ledger.jsonl"), ~s({"seq": 99999, "entry": {"kind": "to), [:append])
    kill_and_wait(Ledger.name(c))
    assert Ledger.entries(c) == before
    assert {:ok, 2} = Ledger.append(c, %{"kind" => "after-tear"})
    assert List.last(Ledger.read(Path.join(dir, "ledger.jsonl")))["entry"] == %{"kind" => "after-tear"}
  end
end
