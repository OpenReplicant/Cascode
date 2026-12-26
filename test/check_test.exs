defmodule Cascode.CheckTest do
  use ExUnit.Case, async: true
  import ExUnit.CaptureLog

  alias Cascode.{Ledger, Decision, Session}
  alias Cascode.Decision.Check
  alias Cascode.Tier.{RuleMatch, Skills}

  @moduletag :tmp_dir
  @look_up "test/fixtures/skills/look-up"
  @later [%{"when" => %{"all" => []}, "action" => "later", "confidence" => 1}]

  # a text ends with what is right, which only the judge reads
  defp judged(%{"text" => text}), do: {:ok, text |> String.split() |> List.last()}
  defp sure(_), do: {:ok, %{"lookup" => 0.99, "answer" => 0.01}}

  defp implementation(check, more \\ []) do
    judge = Keyword.merge([run: &judged/1, by: "judge", for: [:private, :open]], check[:judge] || [])
    check = Keyword.merge([share: 1], check) |> Keyword.put(:judge, judge)
    Keyword.merge([run: &sure/1, cuts: %{"lookup" => 0.8, "answer" => 0.8}, by: "v1", check: check], more)
  end

  defp opts(tmp, implementation) do
    skills = {Skills, dirs: [@look_up], implementations: %{"needs-lookup" => implementation}}
    [ledger_path: Path.join(tmp, "l.jsonl"), tiers: [skills, {RuleMatch, rules: @later}]]
  end

  defp open(tmp, implementation), do: tmp |> opts(implementation) |> Cascode.new() |> elem(1)

  defp say(loop, text, more \\ %{}),
    do: loop |> Cascode.decide(Map.merge(%{"env" => "chat", "text" => text}, more)) |> elem(0)

  defp entries(loop, kind), do: for(%{"entry" => %{"kind" => ^kind} = e} <- Ledger.read(loop.ledger.path), do: e)

  # stops "lookup", in as few checks as that takes
  defp stop(loop) do
    for _ <- 1..10, do: say(loop, "right is answer")
    capture_log(fn -> assert %{judged: 10, stopped: [%{"checked" => 10, "agreed" => 0}]} = Check.run(loop) end)
  end

  test "a stopped answer starts no sub-agent either", %{tmp_dir: tmp} do
    own = [dirs: [@look_up], implementations: %{"needs-lookup" => implementation([])}, starts: %{"lookup" => "reader"}]
    opts = [ledger_path: Path.join(tmp, "l.jsonl"), tiers: [{Skills, own}, {RuleMatch, rules: @later}]]
    {:ok, loop} = Cascode.new(opts)
    assert %{"tried" => [%{"start" => %{"agent" => "reader"}} | _]} = say(loop, "right is answer")

    capture_log(fn ->
      for _ <- 1..9, do: say(loop, "right is answer")
      assert %{stopped: [_]} = Check.run(loop)
    end)

    assert %{"action" => "later", "tried" => [offered | _]} = say(loop, "right is lookup")
    assert %{"asked" => [%{"reason" => "stopped"}]} = offered
    refute is_map_key(offered, "start")
  end

  test "a decision that goes stale is caught, though its scores stay as high as ever", %{tmp_dir: tmp} do
    loop = open(tmp, implementation(share: 0.5))

    say = fn rand, right ->
      say(loop, "right is #{if :rand.uniform_s(rand) |> elem(0) < right, do: "lookup", else: "answer"}")
    end

    seeds = Stream.iterate(:rand.seed_s(:exsss, {1, 2, 3}), &(&1 |> :rand.uniform_s() |> elem(1)))
    {before, later} = {Enum.take(seeds, 200), Stream.drop(seeds, 200)}

    # right 19 times in 20 while its inputs are like its examples
    for chunk <- Enum.chunk_every(before, 20) do
      for rand <- chunk, do: assert(%{"action" => "lookup"} = say.(rand, 0.95))
      assert %{stopped: []} = Check.run(loop)
    end

    good = length(entries(loop, "check"))

    # then 6 in 10
    after_change = fn ->
      later
      |> Stream.chunk_every(20)
      |> Enum.reduce_while(0, fn chunk, n ->
        for rand <- chunk, do: say.(rand, 0.6)
        if Check.run(loop).stopped == [], do: {:cont, n + 20}, else: {:halt, n + 20}
      end)
    end

    {answers, log} = with_log(after_change)
    assert log =~ "no longer says"
    # the same choice, so the same numbers, each time
    assert {good, length(entries(loop, "check")) - good, answers} == {112, 44, 80}
    assert [%{"checked" => _, "agreed" => _, "target" => 0.9}] = entries(loop, "stopped")

    # the step is not sure now, and the next level takes it
    assert %{"action" => "later", "tried" => [%{"asked" => [asked]} | _]} = say(loop, "right is lookup")
    assert %{"said" => nil, "stopped" => "lookup", "reason" => "stopped", "scores" => _} = asked
    # what is said no more is checked no more
    assert %{judged: 0, stopped: []} = Check.run(loop)
  end

  test "one that keeps its target is rarely stopped, however often its record is looked at" do
    # the check at which each of 1000 records is stopped, `nil` when 1000 checks do not stop it
    stops = fn right ->
      {stops, _} =
        Enum.map_reduce(1..1000, :rand.seed_s(:exsss, {1, 2, 3}), fn _, rand ->
          Enum.reduce_while(1..1000, {nil, nil, rand}, fn n, {_, record, rand} ->
            {u, rand} = :rand.uniform_s(rand)
            record = Check.add(record, u < right, 0.9)
            if Check.over?(record), do: {:halt, {n, record, rand}}, else: {:cont, {nil, record, rand}}
          end)
          |> then(fn {n, _, rand} -> {n, rand} end)
        end)

      stops |> Enum.reject(&is_nil/1) |> Enum.sort()
    end

    median = &Enum.at(&1, div(length(&1), 2))
    [better, exact, stale, bad] = for right <- [0.95, 0.9, 0.7, 0.5], do: stops.(right)

    # better than it promised; just as good; and two that went stale
    assert better == []
    assert length(exact) == 27
    assert {length(stale), median.(stale)} == {1000, 51}
    assert {length(bad), median.(bad)} == {1000, 23}
  end

  test "a restart keeps a stop and the record; another implementation starts clean, and a person's word ends it", %{
    tmp_dir: tmp
  } do
    loop = open(tmp, implementation([]))
    for _ <- 1..9, do: say(loop, "right is answer")
    assert %{judged: 9, stopped: []} = Check.run(loop)
    Cascode.close(loop)

    loop = open(tmp, implementation([]))
    say(loop, "right is answer")
    log = capture_log(fn -> assert %{judged: 1, stopped: [%{"checked" => 10}]} = Check.run(loop) end)
    assert log =~ ~s[needs-lookup (v1) no longer says "lookup": its judge agreed with 0 of 10]
    Cascode.close(loop)

    # a stop holds without the check too
    loop = open(tmp, Keyword.delete(implementation([]), :check))
    assert %{"action" => "later"} = say(loop, "right is lookup")
    Cascode.close(loop)

    # the other output has a record of its own
    loop = open(tmp, implementation([], run: fn _ -> {:ok, "answer"} end))
    assert %{"action" => "answer"} = say(loop, "right is answer")
    Cascode.close(loop)

    loop = open(tmp, implementation([], by: "v2"))
    assert %{"action" => "lookup"} = say(loop, "right is lookup")
    assert {:error, :not_stopped} = Check.resume(loop, "needs-lookup", "lookup", "person")
    Cascode.close(loop)

    loop = open(tmp, implementation([]))
    assert :ok = Check.resume(loop, "needs-lookup", "lookup", "person")
    assert [%{"source" => "person", "by" => "v1"}] = entries(loop, "resumed")
    assert %{"action" => "lookup"} = say(loop, "right is answer")
    # its "answer" from before, and one miss since, not eleven
    assert %{judged: 2, stopped: []} = Check.run(loop)
    assert {:ok, _} = Ledger.verify(loop.ledger.path)
  end

  test "a private input reaches only a judge that may see it, and the judge is not told what was said", %{tmp_dir: tmp} do
    me = self()
    run = fn given -> send(me, {:judge, given}) && {:ok, "lookup"} end
    loop = open(tmp, implementation(judge: [run: run, for: [:open]]))
    say(loop, "a secret")
    say(loop, "also a secret", %{"private" => true})
    %{"seq" => open} = say(loop, "the weather", %{"private" => false})

    assert %{judged: 1, withheld: 2} = Check.run(loop)
    assert_received {:judge, given}
    assert given == %{"text" => "the weather"}
    refute_received {:judge, _}
    assert [%{"decision" => ^open, "agrees" => true, "judge" => "judge", "said" => "lookup"}] = entries(loop, "check")
    assert [%{"private" => true}, %{"private" => true}] = Check.waiting(loop)
    Cascode.close(loop)

    # by default a judge is taken to be elsewhere
    assert %{for: [:open]} =
             Decision.new!("q", contract(), run: run, by: "a", check: [share: 1, judge: [run: run, by: "b"]]).check
  end

  test "a decision that private content came into is private for a judge, whatever its input said", %{tmp_dir: tmp} do
    loop = open(tmp, implementation(judge: [for: [:open]]))
    say(loop, "right is answer", %{"private" => false})
    [decision] = entries(loop, "decision")
    {:ok, _, _} = Ledger.append(loop.ledger, Map.put(decision, "by", %{"private" => true}))

    assert %{judged: 1, withheld: 1} = Check.run(loop)
    assert [%{"private" => true}] = Check.waiting(loop)
  end

  test "what the judge has no word on is asked once and then waits for a person", %{tmp_dir: tmp} do
    loop = open(tmp, implementation(judge: [run: fn _ -> :not_sure end]))
    %{"seq" => seq} = say(loop, "right is answer")
    log = capture_log(fn -> assert %{judged: 0, no_word: 1} = Check.run(loop) end)
    assert log =~ "1 of 1 checks got no word"
    assert %{judged: 0, no_word: 0} = Check.run(loop)

    assert [%{"decision" => ^seq, "name" => "needs-lookup", "input" => %{"text" => _}} = waits] =
             Check.waiting(loop)

    refute is_map_key(waits, "said")
    assert {:error, _} = Check.word(loop, seq, "needs-lookup", "refund", "person")
    assert {:error, _} = Check.word(loop, seq + 1, "needs-lookup", "answer", "person")
    assert :ok = Check.word(loop, seq, "needs-lookup", "answer", "person")
    assert {:error, _} = Check.word(loop, seq, "needs-lookup", "answer", "person")
    assert %{"judge" => "person", "judged" => "answer", "agrees" => false} = List.last(entries(loop, "check"))
  end

  test "the choice is a set share, the same each time, and knows nothing of the answer", %{tmp_dir: tmp} do
    chosen = for n <- 1..10_000, Check.chosen?("q", n, 0.1), do: n
    assert length(chosen) in 900..1100
    assert Enum.all?(chosen, &Check.chosen?("q", &1, 0.2))

    loop = open(tmp, implementation(share: 0.3))
    seqs = for _ <- 1..30, do: say(loop, "right is lookup")["seq"]
    chosen = Enum.filter(seqs, &Check.chosen?("needs-lookup", &1, 0.3))
    assert chosen != [] and Enum.map(Check.waiting(loop), & &1["decision"]) == chosen
    # one that was not chosen takes no word: people tell of what went wrong
    assert {:error, _} = Check.word(loop, hd(seqs -- chosen), "needs-lookup", "answer", "person")
    assert %{judged: 2} = Check.run(loop, most: 2)
    assert Enum.map(Check.waiting(loop), & &1["decision"]) == Enum.drop(chosen, 2)
  end

  test "a session is checked from outside it, and answers meanwhile", %{tmp_dir: tmp} do
    me = self()

    run = fn _ ->
      send(me, {:judging, self()})
      receive(do: (:go -> {:ok, "answer"}))
    end

    {:ok, session} = Session.start_link(loop: opts(tmp, implementation(judge: [run: run])), input: %{"env" => "chat"})
    ask = fn -> with {:ok, id} <- Session.say(session, "which port?"), do: Session.await(session, id) end
    assert %{reply: "lookup"} = ask.()
    check = Task.async(fn -> Check.run(Session.loop(session)) end)
    assert_receive {:judging, judge}, 5_000
    assert %{reply: "lookup"} = ask.()
    send(judge, :go)
    assert %{judged: 1} = Task.await(check)
    GenServer.stop(session)
  end

  test "no word of a judge reaches a level or System 2's ledger tool", %{tmp_dir: tmp} do
    loop = open(tmp, implementation([]))
    stop(loop)
    said = say(loop, "right is lookup")
    refute inspect(said) =~ "judged"
    refute inspect(said) =~ "agree"

    none = %{
      workspace: nil,
      skills: nil,
      recall: nil,
      note: nil,
      delegates: %{},
      catalog: [],
      tools: nil,
      run: 1,
      hooks: []
    }

    cfg =
      Map.merge(none, %{
        ledger_path: loop.ledger.path,
        outcomes: true,
        private: true,
        unmarked: :private,
        result_chars: 8000
      })

    look = &Cascode.System2.Tools.call("ledger", &1, cfg, fn {:record, _} -> {:ok, 1} end)

    for %{"seq" => seq, "entry" => %{"kind" => kind}} <- Ledger.read(loop.ledger.path) do
      {found?, text} = look.(%{"seq" => seq})
      assert {found?, text} == {kind == "decision", text}
      refute text =~ "judged"
    end

    assert {true, found} = look.(%{"words" => "right"})
    refute found =~ "outcome"
  end

  test "a check that does not fit is refused" do
    run = fn _ -> :not_sure end
    judge = [run: run, by: "b"]

    for bad <- [
          [judge: judge],
          [share: 0],
          [share: 10],
          [share: 1, target: 1],
          [share: 1, judge: [run: run]],
          [share: 1, judge: [run: run, by: "a"]],
          [share: 1, judge: judge ++ [for: [:local]]]
        ],
        do: assert_raise(ArgumentError, fn -> Decision.new!("q", contract(), run: run, by: "a", check: bad) end)

    assert_raise ArgumentError, fn -> Decision.new!("q", contract(), run: run, check: [share: 1]) end
  end

  defp contract,
    do: %{"question" => "?", "input" => ["text"], "allowedAnswers" => ["lookup", "answer"], "right_when" => "?"}
end
