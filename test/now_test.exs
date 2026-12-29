defmodule Cascode.NowTest do
  use ExUnit.Case, async: true
  import ExUnit.CaptureLog
  alias Cascode.{FakeGraph, HTTP, Ledger, Now, Session, StubGateway}
  alias Cascode.Tier.{ExactCache, System2}

  @moduletag :tmp_dir

  @things [
    {"cascode", %{id: "p", name: "Cascode", type: "Project", board: "b1", title: "the loop"}},
    {"s-1", %{id: "d", name: "S-1", type: "Decision", board: "b1", title: "it is small"}},
    {"anna", %{id: "a", name: "Anna", type: "Person", board: "b2", title: "a secret"}},
    {"loner", %{id: "l", name: "Loner", type: "Thing", board: "b1"}}
  ]
  @linked %{"d" => [{"p", 0.6}, {"a", 0.6}]}

  setup do
    %{trouble: start_supervised!({Agent, fn -> nil end})}
  end

  defp graph(ctx, more \\ []),
    do: Keyword.merge([graph: FakeGraph, things: @things, linked: @linked, test: self(), trouble: ctx.trouble], more)

  defp start(ctx, more \\ []) do
    now = start_supervised!({Now, graph(ctx, more)}, id: make_ref(), restart: :temporary)
    assert_receive {:stream, stream}
    {now, stream}
  end

  defp lit(now, opts \\ []), do: now |> Now.lit(20, opts) |> Map.new(&{&1.name, &1.activation})

  test "an event lights what it names, and less so what that is linked to; an answer less, and nothing beside it",
       ctx do
    {now, _} = start(ctx)
    Now.event(now, "What about S-1?")
    assert %{"S-1" => named, "Cascode" => linked} = lit(now)
    assert named > linked
    assert [%{name: "S-1"} | _] = Now.lit(now, 1)

    {other, _} = start(ctx)
    Now.answer(other, "It is S-1.")
    assert [{"S-1", answered}] = other |> lit() |> Enum.to_list()
    assert answered < named
  end

  test "each message fades the rest; another source's event only when it names something", ctx do
    {now, _} = start(ctx)
    Now.event(now, "Loner")
    first = lit(now)["Loner"]
    Now.event(now, "and then?")
    second = lit(now)["Loner"]
    assert second < first * 0.9

    for _ <- 1..30, do: Now.event(now, %{"type" => "tick", "source" => "timer", "data" => %{"n" => 1}})
    assert_in_delta lit(now)["Loner"], second, 0.01

    # what counts of an event is in its subject and its data, however deep
    Now.event(now, %{"type" => "alert", "source" => "monitor", "data" => %{"about" => [%{"x" => "Cascode"}]}})
    assert %{"Cascode" => _, "Loner" => third} = lit(now)
    assert third < second * 0.9
  end

  test "a change lights what changed, less than an answer would, and what is removed goes out", ctx do
    {now, stream} = start(ctx, tell: self())
    [{_, cascode} | _] = @things
    send(stream, {:changes, [{:changed, cascode}]})
    assert_receive {Now, ^now, [%{name: "Cascode", activation: a}]}
    assert a < Cascode.Now.Activation.numbers!().answer

    assert_receive {:stream, ^stream}
    send(stream, {:changes, [{:removed, "p"}]})
    assert_receive {Now, ^now, []}

    # what waits for changes ends with it
    ref = Process.monitor(stream)
    GenServer.stop(now)
    assert_receive {:DOWN, ^ref, _, _, _}
  end

  test "the text is of the most active, each with a part of the room, and not what was said before", ctx do
    {now, _} = start(ctx)
    assert Now.text(now) == {:ok, ""}
    Now.event(now, "S-1 and Loner")
    {:ok, text} = Now.text(now)
    assert text =~ "**S-1** (Decision)\n- all of S-1"
    assert text =~ "**Loner**"
    assert {:ok, ""} = Now.text(now, said: "before\n" <> text)
    {:ok, short} = Now.text(now, max: 150)
    assert short =~ "**S-1**" and short =~ "**Loner**" and String.length(short) <= 150
  end

  test "a task that is not private gets nothing of a private board, nor the graph's text on what is open", ctx do
    {now, _} = start(ctx, open: ["projects"])
    Now.event(now, "Anna on S-1")
    assert %{"Anna" => _, "S-1" => _} = lit(now)
    refute is_map_key(lit(now, private: false), "Anna")
    assert is_map_key(lit(now, private: false), "S-1")

    {:ok, text} = Now.text(now, private: false)
    assert text =~ "**S-1** (Decision): it is small"
    refute text =~ "Anna" or text =~ "secret" or text =~ "a private place"
    refute_received {:view, _}

    # nothing is open unless it is said to be
    {closed, _} = start(ctx)
    Now.event(closed, "Anna on S-1")
    assert lit(closed, private: false) == %{}
    assert Now.text(closed, private: false) == {:ok, ""}
  end

  test "without an answer from the graph it goes on, says so once, and asks again when the graph is back", ctx do
    for trouble <- [:hang, :crash, {:error, "it answered 500"}] do
      Agent.update(ctx.trouble, fn _ -> nil end)
      {now, stream} = start(ctx, limit: 50)
      Now.event(now, "Loner")
      assert %{"Loner" => _} = lit(now)
      assert_receive {:named, "Loner"}
      Agent.update(ctx.trouble, fn _ -> trouble end)

      log =
        capture_log(fn ->
          {us, _} = :timer.tc(fn -> for(_ <- 1..5, do: Now.event(now, "S-1")) && lit(now) end)
          assert us < 1_500_000
          # what was lit is still there, fading
          assert [{"Loner", _}] = now |> lit() |> Enum.to_list()
          assert Now.text(now) == {:ok, ""}
        end)

      # as lines, so that a failure shows what was said twice
      assert [_] = Regex.scan(~r/.*goes on without the graph.*/, log)
      # it was asked once, not for each event
      assert_receive {:named, "S-1"}
      refute_received {:named, "S-1"}

      Agent.update(ctx.trouble, fn _ -> nil end)
      send(stream, {:changes, []})
      assert_receive {:stream, ^stream}
      Now.event(now, "S-1")
      assert %{"S-1" => _} = lit(now)
      assert_receive {:named, "S-1"}
    end
  end

  test "options that cannot work are refused when it starts" do
    for bad <- [
          [],
          [url: "https://x"],
          [url: "http://x", opne: ["projects"]],
          [url: "http://x", links: 9],
          [url: "http://x", keep: 2]
        ],
        do: assert_raise(ArgumentError, fn -> Now.options!(bad) end)

    assert {_, %{keep: 0.5}} = Now.options!(url: "http://x", keep: 0.5)
  end

  ## On a session

  defp session(ctx, replies, own, tiers \\ [], system2 \\ []) do
    {gateway, requests} = StubGateway.start(replies, Cascode.System2.Loop)
    path = Path.join(ctx.tmp_dir, "ledger.jsonl")
    system2 = Keyword.merge([gateway: gateway, model: "m", local: ["m"], time: 20_000], system2)
    loop = [ledger_path: path, tiers: tiers ++ [{System2, system2}]]
    session = start_supervised!({Session, [loop: loop] ++ own}, id: make_ref(), restart: :temporary)
    {session, requests, path}
  end

  defp ask(session, text) do
    {:ok, id} = Session.say(session, text)
    Session.await(session, id, 10_000)
  end

  defp entries(path, kind), do: for(%{"entry" => %{"kind" => ^kind} = e} <- Ledger.read(path), do: e)

  test "System 2 gets what is active after the task, once, and the start of the prompt stays as it was", ctx do
    {session, requests, path} = session(ctx, ["Yes.", "Still yes."], now: graph(ctx))
    assert %{now: []} = Session.subscribe(session)
    assert %{state: :answered} = turn = ask(session, "Is S-1 right?")
    assert "now" in Enum.map(turn.steps, & &1.name)
    assert_received {Session, ^session, {:now, [%{name: "S-1"} | _]}}
    ask(session, "Sure about S-1? And Loner?")

    assert [%{"messages" => first}, %{"messages" => second}] = requests.()
    assert [%{"role" => "system", "content" => prompt}, %{"content" => task}] = first
    refute prompt =~ "S-1"
    assert task =~ ~r/\AIs S-1 right\?\n\n\[What is known.*all of S-1/s
    # all that the first request had is how the second begins, and what it told of is not told again
    assert Enum.take(second, 2) == first
    assert %{"content" => next} = List.last(second)
    assert next =~ "all of Loner"
    refute next =~ "all of S-1"

    # what was active is with the decision, and not in its input
    assert [%{"lit" => [%{"id" => "d", "name" => "S-1", "type" => "Decision", "activation" => a} | _]} = decision, _] =
             entries(path, "decision")

    assert a > 0 and a <= 1
    assert decision["input"] == %{"text" => "Is S-1 right?"}
  end

  test "what the assistant says lights a thing too, less than a message that names it would", ctx do
    {session, _, _} = session(ctx, ["That is Loner."], now: graph(ctx))
    Session.subscribe(session)
    ask(session, "Who?")
    assert_receive {Session, ^session, {:now, [%{name: "Loner", activation: a}]}}
    assert a < Cascode.Now.Activation.numbers!().event / 2
  end

  test "an input known from before is known whatever is active", ctx do
    {session, requests, path} = session(ctx, ["No."], [now: graph(ctx)], [{ExactCache, []}])
    input = %{"type" => "alert", "source" => "monitor", "data" => %{"about" => "S-1"}}
    {:ok, _} = Cascode.teach(Session.loop(session), input, %{"action" => "ship"}, "person")
    GenServer.stop(session)
    {session, requests2, _} = session(ctx, ["No."], [now: graph(ctx)], [{ExactCache, []}])

    for text <- [nil, "Loner"] do
      if text, do: ask(session, text)
      {:ok, id} = Session.event(session, input)
      assert %{reply: "ship", tier: "exact_cache"} = Session.await(session, id, 5000)
    end

    assert requests.() == [] and length(requests2.()) == 1
    lit = for %{"tier" => "exact_cache"} = d <- entries(path, "decision"), do: Enum.map(d["lit"], & &1["name"])
    assert [one, two] = lit
    assert "Loner" in two and "Loner" not in one
  end

  test "a decision that is not private neither gets nor records a private thing", ctx do
    now = graph(ctx, open: ["projects"])

    for {own, system2} <- [{[input: %{"private" => false}], []}, {[], [unmarked: :open]}] do
      {session, requests, path} = session(ctx, ["Yes."], [now: now] ++ own, [], system2)
      assert_receive {:stream, _}, 2_000
      assert %{state: :answered} = ask(session, "S-1 and Anna")
      assert [%{"messages" => [_, %{"content" => task}]}] = requests.()
      assert task =~ "**S-1** (Decision): it is small"
      refute task =~ "secret" or task =~ "**Anna**"
      assert [%{"lit" => lit}] = entries(path, "decision")
      assert "S-1" in Enum.map(lit, & &1["name"])
      refute "Anna" in Enum.map(lit, & &1["name"])
      # the person sees all of it
      assert "Anna" in Enum.map(Session.view(session).now, & &1.name)
      GenServer.stop(session)
      File.rm!(path)
    end
  end

  test "the loop goes on when the graph hangs, and when the picture itself crashes", ctx do
    {session, requests, _} = session(ctx, ["One.", "Two.", "Three."], now: graph(ctx, limit: 50))
    Agent.update(ctx.trouble, fn _ -> :hang end)
    capture_log(fn -> assert %{reply: "One."} = ask(session, "S-1?") end)
    Agent.update(ctx.trouble, fn _ -> nil end)

    old = Session.now(session)
    capture_log(fn -> Process.exit(old, :kill) && assert(%{reply: "Two."} = ask(session, "And?")) end)
    assert Session.now(session) != old
    assert %{reply: "Three."} = ask(session, "S-1?")
    assert List.last(List.last(requests.())["messages"])["content"] =~ "all of S-1"
  end

  test "a search of past decisions does not find one by what was active", ctx do
    replies = ["Yes.", {"ledger", %{"words" => "cascode"}}, "Done."]
    {session, _, _} = session(ctx, replies, now: graph(ctx, linked: %{"l" => [{"p", 0.9}]}))
    ask(session, "Loner?")
    turn = ask(session, "search")
    assert %{out: "No decision matches."} = Enum.find(turn.steps, &(&1.name == "ledger"))
  end

  test "without a picture of now nothing of it is there", ctx do
    {session, requests, path} = session(ctx, ["Yes."], [])
    assert %{now: nil} = Session.view(session)
    assert Session.now(session) == nil
    ask(session, "S-1?")
    assert [%{"messages" => [_, %{"content" => "S-1?"}]}] = requests.()
    refute is_map_key(hd(entries(path, "decision")), "lit")
  end

  ## Graphboard

  test "Graphboard is asked as its API says, with the key", _ctx do
    test = self()
    node = fn id, more -> Map.merge(%{"id" => id, "name" => "N" <> id, "type" => "Thing", "board" => "b"}, more) end
    edge = fn a, b, s -> %{"source" => a, "target" => b, "spread" => s} end
    change = fn what, op, id, data -> %{"what" => what, "op" => op, "id" => id, "board" => "b", "data" => data} end

    {_, port} =
      HTTP.serve(fn r, socket ->
        body = if r.body != "", do: JSON.decode!(r.body)
        send(test, {r.path, r.headers["authorization"], body})

        reply =
          case {r.path, body} do
            {"/api/named", _} ->
              %{"named" => [node.("1", %{}), node.("1", %{})]}

            {"/api/neighbours", %{"hops" => 0}} ->
              %{"nodes" => [node.("7", %{"props" => %{"title" => "t"}})], "edges" => []}

            {"/api/neighbours", _} ->
              %{
                "nodes" => for(i <- ~w(1 2 3 4), do: node.(i, if(i == "4", do: %{"status" => "retired"}, else: %{}))),
                "edges" => [edge.("1", "2", 0.5), edge.("3", "1", 0.2), edge.("2", "3", 0.9), edge.("1", "4", 0.9)]
              }

            {"/api/view", _} ->
              %{"text" => "**N1**", "ids" => ["1"]}

            {"/api/boards", _} ->
              [%{"name" => "projects", "id" => "b"}]

            {"/api/changes?after=0-0" <> _, _} ->
              %{"changes" => [change.("node", "added", "1", %{})], "cursor" => "1-1"}

            {"/api/changes?after=1-1" <> _, _} ->
              %{"changes" => [], "cursor" => "1-1"}

            {"/api/changes?after=2-2" <> _, _} ->
              %{
                "changes" => [
                  change.("node", "changed", "5", node.("5", %{"board" => nil})),
                  change.("node", "removed", "6", nil),
                  change.("document", "added", "x", %{"about" => "7"})
                ],
                "cursor" => "3-3"
              }
          end

        HTTP.respond(socket, 200, [], JSON.encode!(reply))
      end)

    alias Cascode.Now.Graphboard, as: G
    opts = [url: "http://127.0.0.1:#{port}", key: fn -> "k" end]
    assert {:ok, [%{id: "1", name: "N1", type: "Thing", board: "b"}]} = G.named(opts, "n1")
    assert_received {"/api/named", "Bearer k", %{"text" => "n1"}}

    # only its own links, in either direction, and none to what is retired
    assert {:ok, links} = G.links(opts, "1")
    assert [{"2", 0.5}, {"3", 0.2}] = links |> Enum.map(fn {t, s} -> {t.id, s} end) |> Enum.sort()
    assert G.view(opts, "1", 900) == {:ok, "**N1**"}
    assert_received {"/api/view", _, %{"ids" => ["1"], "max" => 900, "view" => "about"}}
    assert G.boards(opts) == {:ok, %{"projects" => "b"}}

    # the stream is joined at its end, and says what changed
    assert G.changes(opts, nil, 25_000) == {:ok, [], "1-1"}
    assert {:ok, changes, "3-3"} = G.changes(opts, "2-2", 25_000)
    assert [{:changed, %{id: "5", board: "b"}}, {:changed, %{id: "7", title: "t"}}, {:removed, "6"}] = changes

    assert {:error, "no answer: " <> _} = G.named([url: "http://127.0.0.1:1"], "x")
  end
end
