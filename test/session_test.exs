defmodule Cascode.SessionTest do
  use ExUnit.Case, async: true
  alias Cascode.{Ledger, Session, StubGateway}
  alias Cascode.Tier.System2

  @moduletag :tmp_dir

  # an event of the monitor's cuts in at once
  @alarms [%{"filter" => %{"exact" => %{"source" => "monitor"}}, "cut_in" => 0}]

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
    {own, opts} = Keyword.split(opts, [:ask, :wait, :input, :settings, :limit])
    {hooks, opts} = Keyword.pop(opts, :hooks, [])

    base = [gateway: gateway, model: "m", local: ["m"], workspace: Path.join(ctx.tmp_dir, "files"), time: 20_000]
    loop = fn -> [ledger_path: ctx.path, tiers: [{System2, Keyword.merge(base, opts)}], hooks: hooks] end
    session = start_supervised!({Session, [loop: loop] ++ own}, id: make_ref(), restart: :temporary)
    Process.put(session, requests)
    {session, requests}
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

    # every message is in the ledger; one that was never decided is there without an answer
    assert [%{text: "die", state: :failed}, %{text: "nothing"}, %{text: "yes"}, %{text: "wait", state: :failed}] =
             Session.view(says(ctx, does)).turns
  end

  test "what it works on can be held, given a message and stopped with what was heard", ctx do
    {session, requests} = model(ctx, [{:slow, "One. Two."}, "Then two."])
    assert {:error, _} = Session.hold(session)
    assert {:error, _} = Session.add(session, "x")
    Session.subscribe(session)
    {:ok, id} = Session.say(session, "count")
    assert_receive {Session, _, {:turn, %{id: ^id, said: "One. Two."}}}, 5000
    assert Session.hold(session) == :ok
    assert Session.add(session, "slowly") == :ok
    assert Session.go_on(session) == :ok
    assert Session.interrupt(session, "One.") == :ok
    assert %{state: :interrupted} = Session.await(session, id, 5000)
    assert %{reply: "Then two."} = ask(session, "go on")
    said = List.last(requests.())["messages"]
    assert %{"role" => "assistant", "content" => "One."} = Enum.at(said, -2)
    assert List.last(said)["content"] =~ "Two."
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
    assert eventually(fn -> length(requests.()) == 2 end)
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

    stop_supervised!(session_id(session))
    File.rm!(ctx.path)
    session = says(ctx, does, exchanges: 2)
    for i <- 1..6, do: ask(session, "q#{i}")
    assert [0, 1, 2, 3, 2, 3] = for(_ <- 1..6, do: assert_received({:asked, input}) && length(input["earlier"] || []))
    Process.flag(:trap_exit, true)
    assert {:error, _} = Session.start_link(loop: [ledger_path: ctx.path], exchanges: 0)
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

  # the quick levels (`Says`) and System 2 behind them, on a scripted model
  defp both(ctx, does, replies, own \\ []) do
    {gateway, requests} = StubGateway.start(replies, Cascode.System2.Loop)
    base = [gateway: gateway, model: "m", local: ["m"], workspace: Path.join(ctx.tmp_dir, "files"), time: 20_000]
    loop = [ledger_path: ctx.path, version: "v7", tiers: [{Says, does: does}, {System2, base}]]
    session = start_supervised!({Session, [loop: loop] ++ own}, id: make_ref(), restart: :temporary)
    Process.put(session, requests)
    session
  end

  # the model has been asked, so its first reply is taken. A turn says "thinking" just before its request leaves: one
  # stopped in between leaves that reply for the next
  defp thinking(session) do
    assert eventually(fn -> Process.get(session).() != [] end)
    assert Enum.any?(Session.view(session).turns, &(&1.doing == "thinking"))
  end

  defp alert(source \\ "monitor", more \\ %{}), do: Map.merge(%{"type" => "alert", "source" => source}, more)

  test "an event is in the ledger first; the levels see it without what tells it apart; its decision names it", ctx do
    test = self()
    does = fn input -> send(test, {:asked, input}) && {:answer, "noted", 0.8} end
    session = both(ctx, does, [], input: %{"private" => true})

    assert {:error, "type must be text"} = Session.event(session, %{"source" => "log"})
    assert {:error, "attribute names" <> _} = Session.event(session, alert("s", %{"Bad" => 1}))

    assert {:error, "a person's message is said" <> _} =
             Session.event(session, %{"type" => "message", "source" => "person"})

    {:ok, id} = Session.event(session, alert("monitor", %{"subject" => "disk", "data" => %{"used" => 0.97}}))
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

    [event] = entries(ctx, "event")
    assert %{"event" => %{"type" => "alert", "id" => _, "time" => _, "specversion" => "1.0"}} = event
    [decision] = entries(ctx, "decision")
    assert %{"version" => "v7", "event" => seq} = decision
    assert seq == turn.event
    assert decision["tried"] == [%{"tier" => "says", "action" => "noted", "confidence" => 0.8}]

    # a message is an event too, from a person
    ask(session, "hello")

    assert [_, %{"event" => %{"type" => "message", "source" => "person", "data" => %{"text" => "hello"}}}] =
             entries(ctx, "event")
  end

  test "the quick levels answer an event while System 2 works; what they cannot answer waits for it", ctx do
    test = self()

    does = fn
      %{"type" => "easy"} -> {:answer, "quick", 0.9}
      input -> send(test, {:quick, input["text"] || input["type"]}) && :abstain
    end

    session = both(ctx, does, [:hang, "Slow answer."])
    {:ok, said} = Session.say(session, "think hard")
    assert_receive {:quick, "think hard"}, 1000
    thinking(session)
    {:ok, easy} = Session.event(session, %{"type" => "easy", "source" => "s"})
    assert %{state: :answered, reply: "quick", tier: "says"} = Session.await(session, easy, 2000)
    assert %{state: :working} = Enum.find(Session.view(session).turns, &(&1.id == said))

    {:ok, hard} = Session.event(session, %{"type" => "hard", "source" => "s"})
    assert_receive {:quick, "hard"}, 1000

    assert eventually(fn ->
             match?(%{doing: "waiting for System 2"}, Enum.find(Session.view(session).turns, &(&1.id == hard)))
           end)

    Session.interrupt(session)
    assert %{state: :interrupted} = Session.await(session, said, 5000)
    assert %{state: :answered, reply: "Slow answer.", tier: "system2"} = Session.await(session, hard, 5000)
    # the quick levels were asked once; the decision has what they said, then System 2's
    refute_received {:quick, "hard"}
    decision = List.last(entries(ctx, "decision"))
    assert [%{"tier" => "says"}, %{"tier" => "system2", "action" => _}] = decision["tried"]
  end

  test "an event does not go with a person's message; the exchanges before it do", ctx do
    test = self()
    does = fn input -> send(test, {:asked, input}) && {:answer, "ok", nil} end
    session = says(ctx, does)
    ask(session, "one")
    {:ok, id} = Session.event(session, alert())
    Session.await(session, id, 2000)
    ask(session, "two")
    inputs = for _ <- 1..3, do: assert_received({:asked, input}) && input
    assert [e] = List.last(inputs)["earlier"]
    assert is_integer(e)
  end

  test "a newer event takes the place of one like it that waits, and the ledger says so", ctx do
    {session, _} = model(ctx, [:hang, "a", "b"])
    {:ok, said} = Session.say(session, "busy")
    thinking(session)
    {:ok, a} = Session.event(session, alert("m", %{"subject" => "disk"}), replace: true)
    {:ok, other} = Session.event(session, alert("m", %{"subject" => "cpu"}), replace: true)
    {:ok, b} = Session.event(session, alert("m", %{"subject" => "disk"}), replace: true)
    ids = Enum.map(Session.view(session).turns, & &1.id)
    assert a not in ids and other in ids and b in ids
    assert [%{"why" => "replaced", "event" => _}] = entries(ctx, "dropped")
    Session.interrupt(session)
    Session.await(session, said, 5000)
    assert %{state: :answered} = Session.await(session, other, 5000)
    assert %{state: :answered} = Session.await(session, b, 5000)
  end

  test "an event that was not decided waits again after a restart, and is decided then", ctx do
    {session, _} = model(ctx, [:hang])
    {:ok, _} = Session.say(session, "busy")
    thinking(session)
    {:ok, _} = Session.event(session, %{"type" => "tick", "source" => "timer"})
    stop_supervised!(session_id(session))

    again = says(ctx, fn _ -> {:answer, "seen", nil} end)
    assert [%{text: "busy", state: :failed}, %{source: "timer", id: id}] = Session.view(again).turns
    assert %{state: :answered, reply: "seen", source: "timer", type: "tick"} = Session.await(again, id, 2000)
    stop_supervised!(session_id(again))

    # and the same after another restart, answered once
    third = says(ctx, fn _ -> {:answer, "twice", nil} end)
    assert [%{state: :failed}, %{source: "timer", reply: "seen"}] = Session.view(third).turns
    assert length(entries(ctx, "decision")) == 1
  end

  test "a source may send so many events in a while", ctx do
    session = says(ctx, fn _ -> {:answer, "ok", nil} end, limit: {2, 60_000})
    assert {:ok, _} = Session.event(session, alert())
    assert {:ok, _} = Session.event(session, alert())
    assert {:error, {:too_many, _}} = Session.event(session, alert())
    assert {:ok, _} = Session.event(session, alert("another"))
  end

  test "a subscriber with a filter gets only the turns of the events it wants", ctx do
    session = says(ctx, fn _ -> {:answer, "ok", nil} end)
    assert {:error, _} = Session.subscribe(session, %{"exact" => %{}})
    assert %{turns: [], asking: []} = Session.subscribe(session, %{"exact" => %{"source" => "monitor"}})
    ask(session, "hi")
    {:ok, other} = Session.event(session, alert("log"))
    {:ok, mine} = Session.event(session, alert("monitor"))
    Session.await(session, other, 2000)
    Session.await(session, mine, 2000)
    ids = for {:turn, t} <- changes(session), uniq: true, do: t.id
    assert ids == [mine]
  end

  test "how it cuts in is a setting, in the ledger, and holds after a restart", ctx do
    session = says(ctx, fn _ -> {:answer, "ok", nil} end, settings: %{"messages" => "each"})
    assert %{"messages" => "each", "interrupt" => [%{"cut_in" => 0}]} = Session.settings(session)
    assert {:error, "messages is last or each"} = Session.configure(session, %{"messages" => "all"})

    assert {:error, "cut_in is" <> _} =
             Session.configure(session, %{
               "interrupt" => [%{"filter" => %{"exact" => %{"type" => "a"}}, "cut_in" => -1}]
             })

    assert {:error, _} = Session.configure(session, %{"interrupt" => [%{"filter" => %{"near" => %{}}, "cut_in" => 0}]})
    assert {:error, "settings are interrupt, messages and model"} = Session.configure(session, %{"other" => 1})
    never = [%{"filter" => %{"exact" => %{"source" => "person"}}, "cut_in" => "never"}]
    assert {:ok, %{"messages" => "each", "interrupt" => ^never}} = Session.configure(session, %{"interrupt" => never})
    stop_supervised!(session_id(session))
    again = says(ctx, fn _ -> :abstain end, settings: %{"messages" => "last"})
    assert %{"messages" => "each", "interrupt" => ^never} = Session.settings(again)
  end

  test "a message that may not cut in waits; with each, every one is answered", ctx do
    never = [%{"filter" => %{"exact" => %{"source" => "person"}}, "cut_in" => "never"}]
    {session, _} = model(ctx, ["One.", "Two.", "Three."], settings: %{"interrupt" => never, "messages" => "each"})
    {:ok, one} = Session.say(session, "one")
    {:ok, two} = Session.say(session, "two")
    {:ok, three} = Session.say(session, "three")

    assert [%{reply: "One."}, %{reply: "Two."}, %{reply: "Three."}] =
             Enum.map([one, two, three], &Session.await(session, &1, 5000))
  end

  test "messages close together stop the work once, after the time to cut in", ctx do
    grace = [%{"filter" => %{"exact" => %{"source" => "person"}}, "cut_in" => 150}]
    {session, _} = model(ctx, [:hang, "Both."], settings: %{"interrupt" => grace})
    {:ok, first} = Session.say(session, "first")
    thinking(session)
    {:ok, a} = Session.say(session, "and")
    Process.sleep(80)
    {:ok, b} = Session.say(session, "also")
    Process.sleep(100)
    # the second started the time again
    assert %{state: :working} = Enum.find(Session.view(session).turns, &(&1.id == first))
    assert %{state: :interrupted} = Session.await(session, first, 5000)
    assert %{state: :answered, reply: "Both."} = Session.await(session, b, 5000)
    assert %{state: :interrupted} = Session.await(session, a, 100)
    assert [%{"earlier" => [_, %{"text" => "and"}]}] = Enum.drop(entries(ctx, "run"), 1) |> Enum.map(& &1["input"])
  end

  test "an event may cut in on a message, which goes again after it as a new turn", ctx do
    rules = [%{"filter" => %{"exact" => %{"source" => "monitor"}}, "cut_in" => 0}]
    {session, _} = model(ctx, [:hang, "Seen.", "Answered."], settings: %{"interrupt" => rules})
    {:ok, said} = Session.say(session, "question")
    thinking(session)
    {:ok, alarm} = Session.event(session, alert())
    assert %{state: :answered, reply: "Seen."} = Session.await(session, alarm, 5000)
    assert %{state: :interrupted, why: "put back"} = Enum.find(Session.view(session).turns, &(&1.id == said))
    assert %{text: "question", id: copy} = List.last(Session.view(session).turns)
    assert %{state: :answered, reply: "Answered."} = Session.await(session, copy, 5000)
    # the turn put back is not said again with it
    assert %{"text" => "question"} = List.last(entries(ctx, "run"))["input"] |> Map.take(["text", "earlier"])
  end

  test "a timer sends its ticks; one that waits is replaced by the next", ctx do
    {session, _} = model(ctx, [:hang, "tick 1"])
    {:ok, said} = Session.say(session, "busy")
    thinking(session)
    start_supervised!({Cascode.Source.Timer, session: session, every: 20, type: "check", data: %{"n" => 1}}, id: :timer)
    # not a guess at how many fit into some time: a busy machine is slower
    assert eventually(fn -> length(entries(ctx, "dropped")) >= 3 end)
    stop_supervised!(:timer)
    ticks = for %{source: "timer"} = t <- Session.view(session).turns, do: t
    assert [%{state: :waiting, type: "check"}] = ticks
    Session.interrupt(session)
    Session.await(session, said, 5000)
    assert %{state: :answered} = Session.await(session, hd(ticks).id, 5000)
  end

  test "an outcome names its decision by number or by its event, and only a decision", ctx do
    session = says(ctx, fn _ -> {:answer, "noted", 0.9} end)
    {:ok, id} = Session.event(session, alert("monitor", %{"id" => "a-1"}))
    %{decision: seq} = Session.await(session, id, 5000)
    # the session writes its own after it has answered, so it may come after what follows here
    own(ctx, 1)

    assert {:ok, ^seq} = Session.outcome(session, %{"event" => "a-1", "source" => "monitor"}, %{"source" => "env"})
    assert {:ok, ^seq} = Session.outcome(session, %{"decision" => seq}, %{"source" => "look-back", "result" => "bad"})
    assert {:error, {:missing, _}} = Session.outcome(session, %{"decision" => seq - 1}, %{"source" => "env"})

    assert {:error, {:missing, _}} =
             Session.outcome(session, %{"event" => "b", "source" => "monitor"}, %{"source" => "e"})

    assert {:error, "name a" <> _} = Session.outcome(session, %{"event" => "a-1"}, %{"source" => "env"})
    assert {:error, "an outcome is" <> _} = Session.outcome(session, %{"decision" => seq}, %{"result" => "good"})

    assert {:error, "a \"result\"" <> _} =
             Session.outcome(session, %{"decision" => seq}, %{"source" => "e", "result" => 1})

    assert {:error, "an outcome is at most" <> _} =
             Session.outcome(session, %{"decision" => seq}, %{"source" => "e", "x" => String.duplicate("x", 5000)})

    # the session's own is kept apart from anyone else's
    assert {:error, "the source" <> _} = Session.outcome(session, %{"decision" => seq}, %{"source" => "session"})

    assert [%{"source" => "session"}, %{"source" => "env"}, %{"result" => "bad"}] = outcomes(ctx, seq)
  end

  defp outcomes(ctx, seq), do: for(%{"decision" => ^seq, "outcome" => o} <- entries(ctx, "outcome"), do: o)

  # what the session itself wrote, once it has
  defp own(ctx, count) do
    look = fn -> for %{"outcome" => %{"source" => "session"} = o} <- entries(ctx, "outcome"), do: o end
    assert eventually(fn -> length(look.()) >= count end)
    look.()
  end

  test "each decision has one outcome of the session's: how it ended, the time and the tokens, and no verdict", ctx do
    {session, _} = model(ctx, [{"read", %{"path" => "a.txt"}}, "It is 7421."])
    turn = ask(session, "What is the code?")
    assert [outcome] = own(ctx, 1)
    assert %{"ended" => "answered", "tokens" => tokens, "waited_ms" => waited} = outcome
    assert tokens == turn.took["tokens"] and tokens > 0
    assert waited + 1 >= turn.took["ms"]
    assert Map.keys(outcome) == ~w(ended source tokens waited_ms)
    assert [%{"decision" => seq}] = entries(ctx, "outcome")
    assert seq == turn.decision
    # opening the ledger again adds none
    stop_supervised!(session_id(session))
    {session, _} = model(ctx, ["x"])
    assert [%{state: :answered, rating: nil}] = Session.view(session).turns
    assert length(entries(ctx, "outcome")) == 1
  end

  test "an interrupted answer says what stopped it, and whether it goes again", ctx do
    {session, _} = model(ctx, [:hang, :hang, :hang])
    {:ok, _} = Session.say(session, "one")
    thinking(session)
    {:ok, two} = Session.say(session, "two")
    assert [%{"ended" => "interrupted", "stopped_by" => "message"} = first] = own(ctx, 1)
    refute Map.has_key?(first, "again")
    assert eventually(fn -> match?(%{doing: "thinking"}, List.last(Session.view(session).turns)) end)
    Session.interrupt(session)
    Session.await(session, two, 5000)
    assert [_, %{"ended" => "interrupted", "stopped_by" => "request"}] = own(ctx, 2)
    {:ok, _} = Session.say(session, "three")
    assert eventually(fn -> match?(%{doing: "thinking"}, List.last(Session.view(session).turns)) end)
    Session.new(session)
    assert [_, _, %{"ended" => "interrupted", "stopped_by" => "conversation"}] = own(ctx, 3)
  end

  test "one put back for an event says so, and its next decision has an outcome of its own", ctx do
    rules = [%{"filter" => %{"exact" => %{"source" => "monitor"}}, "cut_in" => 0}]
    {session, _} = model(ctx, [:hang, "Seen.", "Answered."], settings: %{"interrupt" => rules})
    {:ok, _} = Session.say(session, "question")
    thinking(session)
    {:ok, _} = Session.event(session, alert())

    assert [%{"ended" => "interrupted", "stopped_by" => "event", "again" => true}, seen, answered] = own(ctx, 3)
    assert %{"ended" => "answered"} = seen
    assert %{"ended" => "answered"} = answered
    assert length(entries(ctx, "outcome")) == length(entries(ctx, "decision"))
  end

  defp stopped?(pid) do
    case Process.info(pid, :messages) do
      {:messages, waiting} ->
        Enum.any?(waiting, &(&1 in [{:told, {:interrupt, nil}}, {:cascode, :interrupt, nil}]))

      # the stop has ended it
      nil ->
        true
    end
  end

  test "wherever a stop finds the work before the model has it, it is interrupted and goes again", ctx do
    test = self()

    for stage <- ~w(UserPromptSubmit PreTier SessionStart PreModelCall) do
      ctx = %{ctx | path: Path.join(ctx.tmp_dir, "#{stage}.jsonl")}
      times = :counters.new(1, [])

      # the first to come here waits until it has been stopped
      hold = fn _ ->
        :counters.add(times, 1, 1)
        if :counters.get(times, 1) == 1, do: send(test, {:at, stage, self()}) && receive(do: (:go -> :ok)), else: :ok
      end

      own = [settings: %{"interrupt" => @alarms}, hooks: [{stage, hold}]]
      {session, requests} = model(ctx, ["Seen.", "Answered."], own)
      {:ok, _} = Session.say(session, "question")
      assert_receive {:at, ^stage, pid}, 5000
      {:ok, _} = Session.event(session, alert())
      # the stop goes from one process to the next, so it may take a moment to get there
      assert Enum.any?(1..500, fn _ -> stopped?(pid) or (Process.sleep(10) && false) end)
      send(pid, :go)

      assert [%{"ended" => "interrupted", "stopped_by" => "event", "again" => true}, _, _] = own(ctx, 3)
      assert [%{"by" => %{"reason" => "interrupted"}}, _, _] = entries(ctx, "decision")
      assert length(requests.()) == 2

      assert [%{text: "question", why: "put back"}, %{reply: "Seen."}, %{text: "question", reply: "Answered."}] =
               Session.view(session).turns
    end
  end

  test "a run that passed a cap, one that failed, and an input that nothing answered", ctx do
    {session, _} = model(ctx, [:hang], time: 100)
    assert %{state: :failed} = ask(session, "slow")
    assert [%{"ended" => "capped", "why" => "out of time (100 ms)"}] = own(ctx, 1)
    stop_supervised!(session_id(session))

    does = fn
      %{"text" => "die"} -> raise "no"
      %{"text" => "wrong"} -> {:abstain, %{"reason" => "the model failed: 500\nmore"}}
      _ -> :abstain
    end

    session = says(ctx, does)
    ask(session, "wrong")
    ask(session, "nothing")
    assert [_, %{"ended" => "failed", "why" => "the model failed: 500"}, %{"ended" => "abstained"} = none] = own(ctx, 3)
    refute Map.has_key?(none, "tokens")
    # one that crashed has no decision, so there is nothing to say it of
    ExUnit.CaptureLog.capture_log(fn -> assert %{state: :failed, decision: nil} = ask(session, "die") end)
    assert length(own(ctx, 3)) == 3
  end

  test "an event that the quick levels answer has one too, and one passed on has it when it is decided", ctx do
    does = fn input -> if input["type"] == "easy", do: {:answer, "quick", 0.9}, else: :abstain end
    session = both(ctx, does, ["Slow answer."])
    {:ok, easy} = Session.event(session, %{"type" => "easy", "source" => "s"})
    easy = Session.await(session, easy, 5000)
    assert [quick] = own(ctx, 1)
    assert %{"ended" => "answered", "waited_ms" => _} = quick
    refute Map.has_key?(quick, "tokens")
    {:ok, hard} = Session.event(session, %{"type" => "hard", "source" => "s"})
    hard = Session.await(session, hard, 5000)
    assert [_, %{"ended" => "answered", "tokens" => _}] = own(ctx, 2)
    assert [e, h] = for(o <- entries(ctx, "outcome"), do: o["decision"])
    assert {e, h} == {easy.decision, hard.decision}
  end

  test "a sub-agent's end is in it", ctx do
    replies = [{"delegate", %{"agent" => "reader", "brief" => "Find it."}}, :hang, "It is not there."]
    {session, _} = model(ctx, replies, delegates: %{"reader" => [description: "reads", time: 200]})
    turn = ask(session, "The code?")
    assert turn.state == :answered
    child = Enum.find_value(turn.steps, & &1.child)

    assert [%{"ended" => "answered", "agents" => [agent]}] = own(ctx, 1)
    assert %{"agent" => "reader", "run" => ^child, "ended" => "capped", "why" => "out of time" <> _, "ms" => _} = agent
  end

  # a sub-agent that has asked the model twice when its tool, `recall`, does what it does
  defp two_deep(ctx, recall) do
    replies = [
      {"delegate", %{"agent" => "reader", "brief" => "Find it."}},
      {"read", %{"path" => "a.txt"}},
      {"recall", %{"query" => "q"}}
    ]

    {session, _} = model(ctx, replies, delegates: %{"reader" => [description: "reads", recall: recall]})
    {:ok, _} = Session.say(session, "The code?")
    session
  end

  test "a sub-agent killed with the run above it is cut off, and what it took is counted", ctx do
    test = self()
    session = two_deep(ctx, fn _ -> send(test, :stuck) && Process.sleep(:infinity) end)
    assert_receive :stuck, 5000
    Session.interrupt(session)
    assert [%{"ended" => "interrupted", "tokens" => 330, "agents" => [agent]}] = own(ctx, 1)
    assert %{"agent" => "reader", "ended" => "cut off", "tokens" => 220} = agent
  end

  test "of a run that crashed, its own calls and its sub-agent's are counted", ctx do
    two_deep(ctx, fn _ -> Process.exit(self(), :kill) end)
    assert [%{"ended" => "failed", "why" => "the run crashed" <> _, "tokens" => 330, "agents" => [agent]}] = own(ctx, 1)
    assert %{"ended" => "cut off", "tokens" => 220} = agent
  end

  test "what cuts in when the work is done and its result on its way does not have it done again", ctx do
    test = self()
    recall = fn _ -> send(test, {:at, self()}) && receive(do: (:go -> {:ok, "x"})) end
    {session, _} = model(ctx, [{"recall", %{"query" => "q"}}, "Seen.", "Said."], recall: recall)
    {:ok, event} = Session.event(session, alert())
    assert_receive {:at, loop}, 5000
    ref = Process.monitor(:sys.get_state(session).work.pid)

    # the message is in the session's mailbox before the result is
    :sys.suspend(session)
    said = Task.async(fn -> Session.say(session, "hello") end)

    assert eventually(fn ->
             {:messages, all} = Process.info(session, :messages)
             Enum.any?(all, &match?({:"$gen_call", _, {:say, _}}, &1))
           end)

    send(loop, :go)
    assert_receive {:DOWN, ^ref, _, _, _}, 5000
    :sys.resume(session)

    {:ok, said} = Task.await(said)
    assert %{state: :answered, reply: "Said."} = Session.await(session, said, 5000)
    assert eventually(fn -> :sys.get_state(session).work == nil end)
    assert %{state: :answered, reply: "Seen."} = Enum.find(Session.view(session).turns, &(&1.id == event))
    assert [%{"action" => "reply"}, %{"input" => %{"text" => "hello"}}] = entries(ctx, "decision")
    # it was not interrupted, so nothing stopped it and it does not go again
    assert [%{"ended" => "answered"} = first, _] = own(ctx, 2)
    refute Map.has_key?(first, "again") or Map.has_key?(first, "stopped_by")
  end

  # both stops reach what is being worked on before it can end
  defp stopped_twice(session, one, two) do
    pid = :sys.get_state(session).work.pid
    :erlang.suspend_process(pid)
    results = [one.(), two.()]
    :erlang.resume_process(pid)
    results
  end

  test "a message that a person stopped stays stopped when an event cuts in too; the first stop is the one told of",
       ctx do
    {session, _} = model(ctx, [:hang, "Seen.", "Again."], settings: %{"interrupt" => @alarms})
    {:ok, _} = Session.say(session, "one")
    thinking(session)

    [:ok, {:ok, alarm}] =
      stopped_twice(session, fn -> Session.interrupt(session) end, fn -> Session.event(session, alert()) end)

    assert %{reply: "Seen."} = Session.await(session, alarm, 5000)
    assert eventually(fn -> :sys.get_state(session).work == nil end)
    assert [%{text: "one", state: :interrupted}, %{state: :answered}] = Session.view(session).turns
    assert [%{"ended" => "interrupted", "stopped_by" => "request"} = first, _] = own(ctx, 2)
    refute Map.has_key?(first, "again")
  end

  test "a message that took another's place is answered, also when an event cuts in before that one has ended", ctx do
    rules = [%{"filter" => %{"exact" => %{"source" => "person"}}, "cut_in" => 0} | @alarms]
    {session, _} = model(ctx, [:hang, "Seen.", "Two."], settings: %{"interrupt" => rules})
    {:ok, _} = Session.say(session, "one")
    thinking(session)

    [{:ok, two}, {:ok, alarm}] =
      stopped_twice(session, fn -> Session.say(session, "two") end, fn -> Session.event(session, alert()) end)

    assert %{reply: "Seen."} = Session.await(session, alarm, 5000)
    assert %{state: :answered, reply: "Two."} = Session.await(session, two, 5000)
    assert ["one", "two", _] = for(t <- Session.view(session).turns, do: t.text)
    assert %{"stopped_by" => "message"} = hd(own(ctx, 3))
  end

  test "a person's word is above any other's, whichever came last, also after a restart", ctx do
    session = says(ctx, fn _ -> {:answer, "ok", nil} end)
    %{id: id, decision: seq} = ask(session, "one")
    own(ctx, 1)
    assert %{rating: nil} = hd(Session.view(session).turns)
    {:ok, _} = Session.outcome(session, %{"decision" => seq}, %{"source" => "env", "result" => "bad"})
    :ok = Session.rate(session, id, true)
    {:ok, _} = Session.outcome(session, %{"decision" => seq}, %{"source" => "look-back", "result" => "bad"})
    assert [%{rating: "good"}] = Session.view(session).turns
    stop_supervised!(session_id(session))
    assert [%{rating: "good"}] = Session.view(says(ctx, fn _ -> :abstain end)).turns
  end

  test "what the levels were taught is the same after outcomes, now and when the ledger is opened again", ctx do
    tiers = [{Cascode.Tier.ExactCache, []}]
    {:ok, loop} = Cascode.new(ledger_path: ctx.path, tiers: tiers)
    {:ok, loop} = Cascode.teach(loop, %{"text" => "port?"}, %{"action" => "8110", "confidence" => 0.8}, "system2")
    Cascode.close(loop)

    open = fn ->
      start_supervised!({Session, [loop: [ledger_path: ctx.path, tiers: tiers]]}, id: make_ref(), restart: :temporary)
    end

    session = open.()
    taught = :sys.get_state(session).loop.tiers
    assert %{state: :answered, reply: "8110", confidence: 0.8} = ask(session, "port?")
    own(ctx, 1)
    Session.interrupt(session)
    assert :sys.get_state(session).loop.tiers == taught
    stop_supervised!(session_id(session))
    session = open.()
    assert :sys.get_state(session).loop.tiers == taught
    assert length(entries(ctx, "taught")) == 1
  end

  test "a ledger from before these outcomes opens as it was, and nothing is added to it", ctx do
    {:ok, loop} = Cascode.new(ledger_path: ctx.path, tiers: [{Says, does: fn _ -> {:answer, "ok", 0.5} end}])
    {%{"seq" => seq}, loop} = Cascode.decide(loop, %{"text" => "old"})
    # from before an outcome had to name its source
    {:ok, loop} = Cascode.outcome(loop, seq, %{"result" => "good"})
    {_, loop} = Cascode.decide(loop, %{"text" => "older"})
    Cascode.close(loop)
    before = File.read!(ctx.path)

    assert [%{text: "old", reply: "ok", rating: "good", decision: ^seq}, %{text: "older", rating: nil}] =
             Session.view(says(ctx, fn _ -> :abstain end)).turns

    assert File.read!(ctx.path) == before
  end
end
