defmodule Cascode.ReplayTest do
  @moduledoc """
  Build step 3's check: replaying a ledger recorded by Python Cascode gives the same decisions from the exact cache
  and nearest case at the same settings. The fixture comes from scripts/replay/record_python_ledger.py, which is at the tag archive/python-2.
  """
  use ExUnit.Case, async: true

  @moduletag :tmp_dir
  @fixture Path.expand("fixtures/python_replay.jsonl", __DIR__)

  # Python names System 2 "s2"; the Elixir loop records it as "system2"
  defp sources(py),
    do:
      Enum.map(py, fn
        "s2" -> "system2"
        s -> s
      end)

  test "the Elixir tiers decide every step as Python Cascode's did", %{tmp_dir: dir} do
    [%{"settings" => %{"exact_cache" => ec, "nearest_case" => nc}} | steps] =
      @fixture |> File.read!() |> String.split("\n", trim: true) |> Enum.map(&Cascode.JSON.decode!/1)

    tiers = [
      {Cascode.Tier.ExactCache, sources: sources(ec["sources"]), max_confidence: ec["max_confidence"]},
      {Cascode.Tier.RuleMatch, rules: []},
      {Cascode.Tier.NearestCase,
       embed: {Cascode.TestEmbed, :vec, []},
       k: nc["k"],
       agree: nc["agree"],
       min_similarity: nc["min_similarity"],
       sources: sources(nc["sources"]),
       max_confidence: nc["max_confidence"]},
      {Cascode.Tier.Abstain, []}
    ]

    path = Path.join(dir, "ledger.jsonl")
    {:ok, loop} = Cascode.new(ledger_path: path, tiers: tiers)

    # where every tier abstained, Python asked System 2 and taught its answer; the replay teaches the same
    {got, loop} =
      Enum.map_reduce(steps, loop, fn s, loop ->
        {d, loop} = Cascode.decide(loop, s["input"])

        loop =
          if d["tier"] == "abstain" and s["tier"] == "system2" do
            answer = Map.take(s, ["action", "confidence"])
            {:ok, loop} = Cascode.teach(loop, s["input"], answer, "system2")
            loop
          else
            loop
          end

        got =
          if d["tier"] == "abstain",
            do: {s["step"], "system2", s["action"], s["confidence"]},
            else: {s["step"], d["tier"], d["action"], d["confidence"]}

        {if(d["tier"] == "abstain" and s["tier"] != "system2", do: {s["step"], "abstain", nil, nil}, else: got), loop}
      end)

    # what the loop now decides for every input, after all the teaching
    {at_end, loop} = Enum.map_reduce(steps, loop, &decide_tier/2)
    Cascode.close(loop)

    want = for s <- steps, do: {s["step"], s["tier"], s["action"], s["confidence"]}
    diffs = for {g, w} <- Enum.zip(got, want), g != w, do: %{elixir: g, python: w}
    assert diffs == []

    # the fixture exercises both tiers and System 2
    counts = Enum.frequencies(for {_, t, _, _} <- want, do: t)
    assert counts["exact_cache"] > 0 and counts["nearest_case"] > 0 and counts["system2"] > 0

    # a loop opened again on the same ledger was taught the same, so it decides every input as the first one did
    {:ok, again} = Cascode.new(ledger_path: path, tiers: tiers)
    {after_reopen, again} = Enum.map_reduce(steps, again, &decide_tier/2)
    Cascode.close(again)
    assert after_reopen == at_end
    assert {:ok, _} = Cascode.Ledger.verify(path)
  end

  defp decide_tier(s, loop) do
    {d, loop} = Cascode.decide(loop, s["input"])
    {{d["tier"], d["action"], d["confidence"]}, loop}
  end
end
