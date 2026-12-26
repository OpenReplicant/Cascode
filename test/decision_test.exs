defmodule Cascode.DecisionTest do
  use ExUnit.Case, async: true
  import ExUnit.CaptureLog

  alias Cascode.{Decision, Skill}
  alias Cascode.Tier.Skills

  @moduletag :tmp_dir
  @look_up "test/fixtures/skills/look-up"
  @contract %{"question" => "?", "input" => ["text"], "allowedAnswers" => ["lookup", "answer"], "right_when" => "?"}

  def by_length(%{"text" => t}, long), do: {:ok, if(String.length(t) > long, do: "lookup", else: "answer")}

  defp ask(run, opts \\ [], input \\ %{"text" => "which port?"}),
    do: "q" |> Decision.new!(@contract, [run: run] ++ opts) |> Decision.ask(input)

  defp scores(l, a), do: fn _ -> {:ok, %{"lookup" => l, "answer" => a}} end

  test "an implementation answers by name or by scores and cuts; a score alone decides nothing" do
    assert {"lookup", %{"said" => "lookup"}} = ask({__MODULE__, :by_length, [3]})
    cuts = [cuts: %{"lookup" => 0.1, "answer" => 0.95}]
    # the likelier answer is not the one said: a cut may be far from a half
    assert {"lookup", %{"scores" => %{"lookup" => 0.2}}} = ask(scores(0.2, 0.8), cuts)
    assert {"answer", _} = ask(scores(0.03, 0.97), cuts)
    assert {nil, %{"scores" => _}} = ask(scores(0.06, 0.94), cuts)
    assert {nil, _} = ask(scores(0.5, 0.96), cuts)
    assert {nil, _} = ask(scores(1.0, 0.0))
  end

  test "it is given the contract's fields and nothing else" do
    me = self()
    ask(fn given -> send(me, given) && :not_sure end, [], %{"text" => "x", "expect" => "lookup"})
    assert_received %{"text" => "x"} = given when map_size(given) == 1
    assert {nil, %{"reason" => "no text in the input"}} = ask(fn _ -> flunk("asked") end, [], %{"goal" => "x"})
  end

  test "whatever goes wrong is not sure, and neither harms the loop nor waits for ever" do
    for {run, why} <- [
          {fn _ -> raise "no model" end, "no model"},
          {fn _ -> exit(:gone) end, "gone"},
          {fn _ -> Process.exit(self(), :kill) && Process.sleep(1000) end, "killed"},
          {fn _ -> Process.sleep(:infinity) end, "no answer in 300 ms"},
          {fn _ -> {:ok, "refund"} end, "outside its answers"},
          {fn _ -> {:ok, %{"lookup" => "high"}} end, "other than scores"},
          {fn _ -> {:ok, nil} end, "outside its answers"},
          {fn _ -> {:error, :econnrefused} end, "econnrefused"},
          {fn _ -> "lookup" end, "neither"}
        ] do
      assert {nil, %{"said" => nil, "reason" => reason}} = ask(run, time: 300)
      assert reason =~ why
    end

    assert {nil, record} = ask(fn _ -> :not_sure end, by: "v1")
    assert %{"by" => "v1", "name" => "q"} = record
    refute_received _
  end

  test "an implementation or a contract that does not fit is refused" do
    for bad <- [
          [run: "x"],
          [run: &by_length/2],
          [run: &{:ok, &1}, cuts: %{"refund" => 1}],
          [run: &{:ok, &1}, cuts: %{"lookup" => "1"}]
        ],
        do: assert_raise(ArgumentError, fn -> Decision.new!("q", @contract, bad) end)

    for bad <- [
          %{"allowedAnswers" => ["one"]},
          %{"input" => []},
          %{"question" => nil},
          %{"cuts" => %{}},
          %{"allowedAnswers" => ["a", "a"]},
          %{"right_when" => nil}
        ],
        do: assert_raise(ArgumentError, fn -> Decision.check!(%{"q" => Map.merge(@contract, bad)}) end)
  end

  test "cuts are the lowest scores that were right often enough, and few cases give none" do
    case = fn l, right -> {%{"lookup" => l, "answer" => 1 - l}, right} end
    high = for i <- 1..40, do: case.(0.6 + i / 200, "lookup")
    low = for i <- 1..20, do: case.(i / 100, "answer")
    mixed = for i <- 1..20, do: case.(0.3 + i / 100, Enum.at(["lookup", "answer"], rem(i, 2)))
    cuts = Decision.cuts(high ++ low ++ mixed)
    assert Map.keys(cuts) == ["lookup"]
    assert cuts["lookup"] > 0.4 and cuts["lookup"] <= 0.605
    # equal scores go together: the cut cannot fall between them
    assert Decision.cuts(for i <- 1..60, do: case.(0.5, if(i > 30, do: "lookup", else: "answer"))) == %{}
    assert Decision.wilson(25, 25) >= 0.9 and Decision.wilson(24, 24) < 0.9
  end

  test "a tree asks only on its way, and the ledger keeps what was said whoever decides", %{tmp_dir: tmp} do
    me = self()
    path = Path.join(tmp, "l.jsonl")

    run = fn %{"text" => t} ->
      send(me, {:asked, t})
      l = if t =~ "port", do: 0.9, else: 0.5
      {:ok, %{"lookup" => l, "answer" => 1 - l}}
    end

    skills =
      {Skills, dirs: [@look_up], implementations: %{"needs-lookup" => [run: run, cuts: %{"lookup" => 0.8}, by: "stub"]}}

    rules = [%{"when" => %{"all" => []}, "action" => "later", "confidence" => 1}]
    {:ok, loop} = Cascode.new(ledger_path: path, tiers: [skills, {Cascode.Tier.RuleMatch, rules: rules}])
    say = &%{"env" => "chat", "text" => &1}

    {d, loop} = Cascode.decide(loop, say.("Hello there"))
    assert %{"action" => "answer", "tier" => "skills"} = d
    refute is_map_key(d["by"], "asked")
    refute_received {:asked, _}

    {d, loop} = Cascode.decide(loop, say.("Which port has the gateway?"))
    assert %{"action" => "lookup", "by" => %{"asked" => [%{"by" => "stub", "said" => "lookup"}]}} = d

    # not sure: a later tier decides, and what the decision said lies beside its answer
    {d, loop} = Cascode.decide(loop, say.("Write me a poem"))
    assert %{"action" => "later", "tier" => "rule_match"} = d
    assert [%{"tier" => "skills", "asked" => [%{"said" => nil, "scores" => %{"lookup" => 0.5}}]}, _] = d["tried"]
    Cascode.close(loop)
    assert List.last(Cascode.Ledger.read(path))["entry"]["tried"] == d["tried"]
  end

  test "a skill ships examples for its decisions, and one that does not fit is refused", %{tmp_dir: tmp} do
    {:ok, skill} = Skill.load(@look_up)

    assert [%{"input" => %{"text" => _}, "output" => "lookup", "source" => "written"} | _] =
             Skill.examples(skill, "needs-lookup")

    assert_raise ArgumentError, fn -> Skill.examples(skill, "other") end

    dir = Path.join(tmp, "look-up")
    File.cp_r!(@look_up, dir)
    skill = %{skill | dir: dir}

    for bad <- [
          ~s({"input": {"text": "x"}, "output": "refund", "source": "written"}),
          ~s({"input": {"text": "x", "goal": "y"}, "output": "lookup", "source": "written"}),
          ~s({"input": {"text": "x"}, "output": "lookup"})
        ] do
      File.write!(Path.join(dir, "system1/data/needs-lookup.jsonl"), bad)
      assert_raise ArgumentError, fn -> Skill.examples(skill, "needs-lookup") end
    end

    File.rm_rf!(Path.join(dir, "system1/data"))
    assert Skill.examples(skill, "needs-lookup") == []
  end

  test "a skill whose decision nothing fills, or whose tree and contract disagree, does not run", %{tmp_dir: tmp} do
    log =
      capture_log(fn ->
        assert {:ok, %{skills: none}} = Skills.init([dirs: [@look_up]], [])
        assert none == %{}
      end)

    assert log =~ "nothing fills needs-lookup"

    dir = Path.join(tmp, "look-up")
    File.cp_r!(@look_up, dir)
    file = Path.join(dir, "system1/decisions.json")
    text = File.read!(file)
    File.write!(file, String.replace(text, ~s("answer"]), ~s("reply"])))
    assert {:error, e} = Skill.load(dir)
    assert e =~ ~s(branches on ["answer"])
    File.rm!(file)
    assert {:error, e} = Skill.load(dir)
    assert e =~ "decisions.json does not hold"
  end
end
