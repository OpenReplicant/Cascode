defmodule Cascode.SessionTest do
  use ExUnit.Case, async: true
  alias Cascode.{Ledger, Session, StubGateway}
  alias Cascode.Tier.System2

  @moduletag :tmp_dir

  defmodule Says do
    # a tier that does what it is told to
    @behaviour Cascode.Tier
    def init(opts, _taught), do: {:ok, opts[:does]}
    def decide(input, does), do: does.(input)
  end

  setup ctx do
    File.mkdir_p!(Path.join(ctx.tmp_dir, "files"))
    File.write!(Path.join(ctx.tmp_dir, "files/a.txt"), "the code is 7421\n")
    %{path: Path.join(ctx.tmp_dir, "ledger.jsonl")}
  end

  defp model(ctx, replies, opts \\ []) do
    {gateway, requests} = StubGateway.start(replies, Cascode.System2.Loop)
    {own, opts} = Keyword.split(opts, [:ask, :wait, :input])

    base = [gateway: gateway, model: "m", local: ["m"], workspace: Path.join(ctx.tmp_dir, "files"), time: 20_000]
    loop = fn -> [ledger_path: ctx.path, tiers: [{System2, Keyword.merge(base, opts)}]] end
    {start_supervised!({Session, [loop: loop] ++ own}, id: make_ref(), restart: :temporary), requests}
  end

  defp says(ctx, does, own \\ []) do
    start_supervised!({Session, [loop: [ledger_path: ctx.path, tiers: [{Says, does: does}]]] ++ own},
      id: make_ref(),
      restart: :temporary
    )
  end

  defp ask(session, text) do
    {:ok, id} = Session.say(session, text)
    Session.await(session, id, 10_000)
  end

  defp entries(ctx, kind), do: for(%{"entry" => %{"kind" => ^kind} = e} <- Ledger.read(ctx.path), do: e)

  defp changes(session) do
    receive do
      {Session, ^session, change} -> [change | changes(session)]
    after
      0 -> []
    end
  end

  defp eventually(look, left \\ 500) do
    look.() || (left > 0 && Process.sleep(10) && eventually(look, left - 1))
  end

  defp steps(turn), do: Enum.map(turn.steps, &{&1.kind, &1.name, &1.state})

  test "a message is followed from its arrival to its answer, and is the same after a restart", ctx do
    {session, _} = model(ctx, [{"read", %{"path" => "a.txt"}}, "It is 7421."])
    assert %{turns: [], asking: []} = Session.subscribe(session)
    turn = ask(session, "What is the code?")

    assert %{state: :answered, reply: "It is 7421.", tier: "system2", said: nil, doing: nil, rating: nil} = turn
    assert %{"model" => "m", "steps" => 2} = turn.took
    assert [{:model, "model", :done}, {:tool, "read", :done}, {:model, "model", :done}] = steps(turn)
    assert [%{with: "read"}, %{out: "the code is 7421\n", with: ~s({"path":"a.txt"}), ms: ms}, _] = turn.steps
    assert is_integer(ms)

    seen = for {:turn, t} <- changes(session), do: t
    assert Enum.uniq(Enum.map(seen, & &1.state)) == [:waiting, :working, :answered]
    assert "using read" in Enum.map(seen, & &1.doing)
    assert "It is 7421." in Enum.map(seen, & &1.said)

    # a step is whole in the ledger
    assert %{"tool" => "read", "ok" => true} = Session.entry(session, Enum.at(turn.steps, 1).id)

    assert Session.rate(session, turn.id, false, "too short") == :ok
    assert [%{rating: "bad"} = turn] = Session.view(session).turns
    stop_supervised!(session_id(session))

    {session, requests} = model(ctx, ["Still 7421."])
    assert [again] = Session.view(session).turns
    assert Map.drop(again, [:id]) == Map.drop(turn, [:id])
    assert again.id != turn.id

    # and the model goes on from what it had, with what it looked up
    assert %{reply: "Still 7421."} = ask(session, "Sure?")
    assert [%{"messages" => messages}] = requests.()
    assert ["system", "user", "assistant", "tool", "assistant", "user"] = Enum.map(messages, & &1["role"])
    assert [_, %{"input" => %{"earlier" => [seq]}}] = entries(ctx, "decision")
    assert seq == turn.decision
  end

  defp session_id(session) do
    {:ok, sup} = ExUnit.fetch_test_supervisor()
    Enum.find_value(Supervisor.which_children(sup), fn {id, pid, _, _} -> if pid == session, do: id end)
  end

  test "it answers while the loop is busy; what is said cuts in, and only the last of it is taken", ctx do
    {session, _} = model(ctx, ["First.", :hang])
    first = ask(session, "one")
    Session.subscribe(session)
    {:ok, two} = Session.say(session, "two")
    assert_receive {Session, _, {:turn, %{id: ^two, doing: "thinking"}}}, 5000

    # a rating goes into the ledger in the middle of a decision
    assert Session.rate(session, first.id, true) == :ok
    assert_receive {Session, _, {:turn, %{text: "one", rating: "good"}}}, 1000
    assert %{state: :working} = List.last(Session.view(session).turns)

    waiting = Task.async(fn -> Session.await(session, two) end)
    {:ok, three} = Session.say(session, "three")
    {:ok, four} = Session.say(session, "four")
    assert %{state: :interrupted, steps: []} = Task.await(waiting)
    assert_receive {Session, _, {:turn, %{id: ^four, state: :working}}}, 5000
    assert %{state: :interrupted, decision: nil} = Session.await(session, three)
    assert Session.interrupt(session) == :ok
    assert %{state: :interrupted} = Session.await(session, four)
    assert Session.interrupt(session) == :ok
    assert Session.rate(session, three, true) == {:error, :no_such_decision}
    assert {:ok, _} = Ledger.verify(ctx.path)

    # the one never sent goes along as said, the others by their numbers
    assert %{"earlier" => [a, b, %{"text" => "three", "reply" => "(no answer: interrupted)"}]} =
             List.last(entries(ctx, "run"))["input"]

    assert is_integer(a) and is_integer(b)
  end

  test "a decision that crashes is a turn without an answer, and so is one that a stop cut off", ctx do
    test = self()

    does = fn
      %{"text" => "die"} -> raise "no"
      %{"text" => "wait"} -> send(test, :waiting) && Process.sleep(:infinity)
      %{"text" => "nothing"} -> :abstain
      %{"text" => text} -> {:answer, text, 0.75}
    end

    session = says(ctx, does)

    log =
      ExUnit.CaptureLog.capture_log(fn -> assert %{state: :failed, why: "the loop crashed"} = ask(session, "die") end)

    refute log =~ "ledger_path"
    assert %{state: :failed, why: "every tier abstained"} = ask(session, "nothing")
    # a tier without a model: its action is the answer
    assert %{state: :answered, reply: "yes", tier: "says", confidence: 0.75, steps: [], run: nil} = ask(session, "yes")
    {:ok, _} = Session.say(session, "wait")
    assert_receive :waiting, 1000
    %{work: %{pid: pid}} = :sys.get_state(session)
    ref = Process.monitor(pid)
    stop_supervised!(session_id(session))
    assert_receive {:DOWN, ^ref, _, _, _}, 1000

    # the crashed one left nothing in the ledger: no tier had said anything yet
    assert [%{text: "nothing"}, %{text: "yes"}] = Session.view(says(ctx, does)).turns
  end

  test "a run that a stop cut off is there without an answer", ctx do
    {session, _} = model(ctx, [:hang])
    Session.subscribe(session)
    {:ok, _} = Session.say(session, "long")
    assert_receive {Session, _, {:turn, %{doing: "thinking"}}}, 5000
    ExUnit.CaptureLog.capture_log(fn -> Process.exit(session, :kill) end)
    {session, _} = model(ctx, ["Fine."])
    assert [%{text: "long", state: :failed, why: "stopped before" <> _}] = Session.view(session).turns
    assert %{reply: "Fine."} = ask(session, "and now?")
  end

  test "another conversation begins without the first, also after a restart, and while a message is worked on", ctx do
    {session, requests} = model(ctx, ["One.", :hang])
    ask(session, "one")
    Session.subscribe(session)
    {:ok, two} = Session.say(session, "two")
    assert_receive {Session, _, {:turn, %{id: ^two, doing: "thinking"}}}, 5000
    waiting = Task.async(fn -> Session.await(session, two) end)
    Process.sleep(20)
    assert Session.new(session) == :ok
    assert_receive {Session, _, :new}
    assert Task.await(waiting) == nil
    assert Session.view(session).turns == []
    {:ok, three} = Session.say(session, "three")
    assert_receive {Session, _, {:turn, %{id: ^three, doing: "thinking"}}}, 5000
    assert [_, _, %{"messages" => [_, _]}] = eventually(fn -> if length(requests.()) == 3, do: requests.() end)
    Session.interrupt(session)
    Session.await(session, three)
    stop_supervised!(session_id(session))
    {session, _} = model(ctx, ["x"])
    assert [%{text: "three", state: :interrupted}] = Session.view(session).turns
  end

  test "a named tool waits for a person; an interrupt, the time and a no are all refusals", ctx do
    test = self()
    note = fn text -> send(test, {:noted, text}) && {:ok, "noted"} end
    call = {"note", %{"text" => "x"}}
    {session, _} = model(ctx, [call, "Done.", call, "Not done.", call, "Never."], note: note, ask: ["note"])
    Session.subscribe(session)

    {:ok, one} = Session.say(session, "one")
    assert_receive {Session, _, {:asking, [%{id: id, tool: "note", arguments: ~s({"text":"x"})}]}}, 5000
    refute_received {:noted, _}
    assert %{asking: [%{id: ^id}]} = Session.view(session)
    assert Session.answer(session, id, true) == :ok
    assert %{reply: "Done."} = Session.await(session, one)
    assert_received {:noted, "x"}
    assert Session.answer(session, id, true) == {:error, :not_waiting}

    {:ok, two} = Session.say(session, "two")
    assert_receive {Session, _, {:asking, [%{id: id}]}}, 5000
    Session.answer(session, id, false, "not now")
    assert %{reply: "Not done.", steps: steps} = Session.await(session, two)
    assert %{state: :failed, out: "note was refused: not now" <> _} = Enum.find(steps, &(&1.kind == :tool))

    {:ok, three} = Session.say(session, "three")
    assert_receive {Session, _, {:asking, [_]}}, 5000
    Session.interrupt(session)
    assert %{state: :interrupted} = Session.await(session, three)
    assert Session.view(session).asking == []
    refute_received {:noted, _}

    assert [%{"yes" => true, "by" => "person"}, %{"yes" => false, "reason" => "not now"}, %{"by" => "session"}] =
             entries(ctx, "permission")
  end

  test "nobody's answer is a no", ctx do
    {session, _} =
      model(ctx, [{"note", %{"text" => "x"}}, "No."], note: fn _ -> {:ok, "noted"} end, ask: ["note"], wait: 10)

    assert %{reply: "No.", steps: steps} = ask(session, "one")
    assert Enum.any?(steps, &(&1.kind == :tool and &1.out =~ "nobody answered"))
  end

  test "a sub-agent is a step, with its own inside it and its report on it", ctx do
    replies = [
      {"delegate", %{"agent" => "reader", "brief" => "Find it."}},
      {"read", %{"path" => "a.txt"}},
      "7421, in a.txt.",
      "It is 7421."
    ]

    {session, _} = model(ctx, replies, delegates: %{"reader" => [description: "reads"]})
    turn = ask(session, "The code?")
    assert [_, %{kind: :agent} = agent, a, b, c, _] = turn.steps
    assert %{name: "reader", with: "Find it.", out: "Report from reader" <> _, state: :done, child: child} = agent
    assert agent.run == turn.run
    assert is_integer(agent.ms)
    assert [%{kind: :model, run: ^child}, %{kind: :tool, run: ^child}, %{kind: :model, run: ^child}] = [a, b, c]
    stop_supervised!(session_id(session))
    {session, _} = model(ctx, ["x"])
    assert [%{steps: steps}] = Session.view(session).turns
    assert steps == turn.steps
  end

  test "the oldest exchanges go six at a time, and what goes with every message does", ctx do
    test = self()
    does = fn input -> send(test, {:asked, input}) && {:answer, "ok", nil} end
    session = says(ctx, does, input: %{"class" => "c"})
    for i <- 1..13, do: ask(session, "q#{i}")
    counts = for _ <- 1..13, do: assert_received({:asked, %{"class" => "c"} = input}) && length(input["earlier"] || [])
    assert counts == [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 6]
  end

  test "a ledger has one writer: a second session on the file does not start, and one that lost its ledger ends", ctx do
    session = says(ctx, fn _ -> :abstain end)
    %{loop: %{ledger: ledger}} = :sys.get_state(session)
    ref = Process.monitor(session)

    ExUnit.CaptureLog.capture_log(fn ->
      Process.exit(ledger.pid, :kill)
      assert_receive {:DOWN, ^ref, _, _, _}, 1000
    end)

    Process.flag(:trap_exit, true)

    assert {:error, {:broken_at, 1}} =
             (
               File.write!(ctx.path, "{}\n")
               Session.start_link(loop: [ledger_path: ctx.path])
             )
  end

  test "an event goes to the loop without what tells it apart, and its decision records it with every level's word",
       ctx do
    test = self()
    does = fn input -> send(test, {:asked, input}) && {:answer, "noted", 0.8} end

    session =
      start_supervised!(
        {Session,
         loop: [ledger_path: ctx.path, version: "v7", tiers: [{Cascode.Tier.Abstain, []}, {Says, does: does}]],
         input: %{"private" => true}},
        id: make_ref(),
        restart: :temporary
      )

    assert {:error, "type must be text"} = Session.event(session, %{"source" => "log"})
    assert {:error, "attribute names" <> _} = Session.event(session, %{"type" => "t", "source" => "s", "Bad" => 1})

    {:ok, id} =
      Session.event(session, %{
        "type" => "alert",
        "source" => "monitor",
        "subject" => "disk",
        "data" => %{"used" => 0.97}
      })

    turn = Session.await(session, id, 5000)

    assert %{source: "monitor", type: "alert", text: "alert from monitor about disk", state: :answered, reply: "noted"} =
             turn

    assert_received {:asked, input}

    assert input == %{
             "private" => true,
             "type" => "alert",
             "source" => "monitor",
             "subject" => "disk",
             "data" => %{"used" => 0.97}
           }

    [decision] = entries(ctx, "decision")

    assert %{"version" => "v7", "event" => %{"type" => "alert", "source" => "monitor", "id" => _, "time" => _}} =
             decision

    assert decision["tried"] == [%{"tier" => "abstain"}, %{"tier" => "says", "action" => "noted", "confidence" => 0.8}]

    # a message is recorded as an event too
    ask(session, "hello")
    assert %{"event" => %{"type" => "message", "source" => "person"}} = List.last(entries(ctx, "decision"))
  end

  test "a person's message cuts in; events wait, in order, and a newer one may take the place of one like it", ctx do
    test = self()

    does = fn input ->
      send(test, {:asked, input["text"] || input["type"], self()})
      receive(do: (:go -> {:answer, "done", nil}))
    end

    session = says(ctx, does)
    {:ok, a} = Session.event(session, %{"type" => "a", "source" => "s"})
    assert_receive {:asked, "a", worker}
    {:ok, b} = Session.event(session, %{"type" => "b", "source" => "s"})
    {:ok, c1} = Session.event(session, %{"type" => "c", "source" => "s"}, replace: true)
    {:ok, c2} = Session.event(session, %{"type" => "c", "source" => "s"}, replace: true)
    # the events wait for the one at work; they do not interrupt it
    refute_receive {:asked, _, _}, 50
    {:ok, m} = Session.say(session, "now")
    # a level that is not System 2 is too quick to interrupt: it finishes, and the message goes next
    send(worker, :go)
    assert_receive {:asked, "now", worker2}
    send(worker2, :go)
    assert %{state: :answered, reply: "done"} = Session.await(session, m, 5000)
    assert_receive {:asked, "b", w}
    send(w, :go)
    assert_receive {:asked, "c", w}
    send(w, :go)
    assert %{state: :answered} = Session.await(session, c2, 5000)
    refute_receive {:asked, _, _}, 50

    states = Map.new(Session.view(session).turns, &{&1.id, {&1.state, &1.why}})
    assert {:answered, nil} = states[a]
    assert {:answered, nil} = states[b]
    assert {:interrupted, "replaced"} = states[c1]
  end

  test "events are turns again after a restart, with their source", ctx do
    session = says(ctx, fn _ -> {:answer, "seen", nil} end)
    {:ok, id} = Session.event(session, %{"type" => "tick", "source" => "timer"})
    Session.await(session, id, 5000)
    ask(session, "and you?")
    stop_supervised!(session_id(session))
    again = says(ctx, fn _ -> :abstain end)

    assert [%{source: "timer", type: "tick", text: "tick from timer", reply: "seen"}, %{source: nil, text: "and you?"}] =
             Session.view(again).turns
  end

  test "a timer sends its ticks, and one that waits is replaced by the next", ctx do
    test = self()

    does = fn input ->
      send(test, {:asked, input, self()})
      receive(do: (:go -> {:answer, "ok", nil}))
    end

    session = says(ctx, does)
    start_supervised!({Cascode.Source.Timer, session: session, every: 20, type: "check", data: %{"n" => 1}})
    assert_receive {:asked, %{"type" => "check", "source" => "timer", "data" => %{"n" => 1}}, worker}, 1000
    Process.sleep(150)
    send(worker, :go)
    assert_receive {:asked, _, worker}, 1000
    send(worker, :go)
    states = Enum.map(Session.view(session).turns, & &1.state)
    # several ticks came while the first was worked on; all but the last of them were replaced
    assert Enum.count(states, &(&1 == :interrupted)) >= 3
    assert Enum.count(states, &(&1 == :waiting)) <= 1
  end
end
