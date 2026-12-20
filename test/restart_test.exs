defmodule Cascode.RestartTest do
  @moduledoc "Ledger entries survive a crash of the process running the loop, and the tiers come back as they were."
  use ExUnit.Case, async: true
  alias Cascode.Ledger

  @moduletag :tmp_dir

  defp opts(dir), do: [ledger_path: Path.join(dir, "ledger.jsonl")]

  test "a loop process killed mid-stream loses no acknowledged entry", %{tmp_dir: dir} do
    test = self()

    # a process that runs the loop, acknowledging each decision to the test, until it is killed
    runner =
      spawn(fn ->
        {:ok, l} = Cascode.new(opts(dir))

        Enum.reduce(1..1_000_000, l, fn i, l ->
          input = %{"n" => i}
          {:ok, l} = Cascode.teach(l, input, %{"action" => "a#{i}", "confidence" => 0.9}, "system2")
          {d, l} = Cascode.decide(l, input)
          send(test, {:acked, d["seq"], d})
          l
        end)
      end)

    # every entry is synced to disk, so how long fifty take is the disk's business
    first = for _ <- 1..50, do: assert_receive({:acked, seq, d}, 30_000) && {seq, d}
    ref = Process.monitor(runner)
    Process.exit(runner, :kill)
    assert_receive {:DOWN, ^ref, _, _, :killed}, 30_000
    acked = collect(first)
    {last_seq, _} = Enum.max_by(acked, &elem(&1, 0))

    lines = Ledger.read(Path.join(dir, "ledger.jsonl"))
    assert length(lines) >= last_seq
    for {seq, d} <- acked, do: assert(Enum.at(lines, seq - 1)["entry"] == Map.delete(d, "seq"))

    # opened again, the chain holds, the sequence carries on, and the cache remembers what it was taught
    {:ok, l} = Cascode.new(opts(dir))
    assert {:ok, n} = Ledger.verify(Path.join(dir, "ledger.jsonl"))
    {d, _} = Cascode.decide(l, %{"n" => 1})
    assert %{"tier" => "exact_cache", "action" => "a1", "seq" => seq} = d
    assert seq == n + 1
  end

  defp collect(acc) do
    receive do
      {:acked, seq, d} -> collect([{seq, d} | acc])
    after
      0 -> acc
    end
  end

  test "a line torn by a crash mid-write is cut off and never merges with the next one", %{tmp_dir: dir} do
    {:ok, l} = Cascode.new(opts(dir))
    {_, l} = Cascode.decide(l, %{"before" => "tear"})
    Cascode.close(l)
    path = Path.join(dir, "ledger.jsonl")
    before = Ledger.read(path)
    File.write!(path, ~s({"seq": 2, "entry": {"kind": "to), [:append])

    {:ok, l} = Cascode.new(opts(dir))
    assert Ledger.read(path) == before
    {%{"seq" => 2}, l} = Cascode.decide(l, %{"after" => "tear"})
    Cascode.close(l)
    assert {:ok, 2} = Ledger.verify(path)
  end

  test "an edited, removed or reordered line breaks the chain, and the ledger refuses to open", %{tmp_dir: dir} do
    path = Path.join(dir, "ledger.jsonl")
    {:ok, l} = Cascode.new(opts(dir))
    l = Enum.reduce(1..4, l, fn i, l -> Cascode.decide(l, %{"i" => i}) |> elem(1) end)
    Cascode.close(l)
    good = File.read!(path)
    [a, b, c, d] = String.split(good, "\n", trim: true)

    for {bad, at} <- [
          {[a, String.replace(b, ~s("i":2), ~s("i":9)), c, d], 2},
          {[a, c, d], 2},
          {[a, c, b, d], 2},
          {[a, b, c, "not json", d], 4}
        ] do
      File.write!(path, Enum.join(bad, "\n") <> "\n")
      assert {:error, {:broken_at, ^at}} = Ledger.verify(path)
      assert {:error, {:broken_at, ^at}} = Cascode.new(opts(dir))
    end
  end
end
