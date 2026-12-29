defmodule Cascode.Source.GraphTest do
  use ExUnit.Case, async: true
  import ExUnit.CaptureLog
  alias Cascode.{HTTP, JSON, Ledger, Session}
  alias Cascode.Source.Graph

  @moduletag :tmp_dir
  # the fake graph goes before the source does, at the end of a test
  @moduletag :capture_log

  @key "k3y-not-for-logs"
  @wants [%{"what" => "node", "type" => "Discrepancy", "op" => ["added"]}]

  # A graph that holds `changes`, numbered from 1, and answers at once. `mode` is what goes wrong. The test is told of
  # every request, `{:asked, after, key, mode}`, and of every answer with changes, `{:gave, cursor}`
  setup do
    graph = start_supervised!({Agent, fn -> %{changes: [], mode: :ok} end})
    test = self()

    {_, port} =
      HTTP.serve(fn request, socket ->
        %{mode: mode, changes: changes} = Agent.get(graph, & &1)
        q = (URI.parse(request.path).query || "") |> URI.decode_query()
        view? = String.ends_with?(URI.parse(request.path).path, "/api/view")
        send(test, {:asked, q["after"], request.headers["authorization"], mode})

        case mode do
          :ok when request.path == "/api/me" ->
            HTTP.respond(socket, 200, [], JSON.encode!(%{"id" => "me", "name" => "board"}))

          :ok when view? ->
            %{"ids" => ids, "max" => max} = asked = JSON.decode!(request.body)
            may = if asked["actions"], do: "\n- may be done, with `act`: \"expect it later\""
            text = Enum.map_join(ids, "\n\n", &"**#{&1}** owes 1840, at most #{max}#{may}")
            HTTP.respond(socket, 200, [], JSON.encode!(%{"text" => text, "ids" => ids}))

          :ok ->
            from = if q["after"] == "now", do: length(changes), else: number(q["after"])
            some = changes |> Enum.drop(from) |> Enum.take(String.to_integer(q["limit"]))
            cursor = "0-#{from + length(some)}"
            HTTP.respond(socket, 200, [], JSON.encode!(%{"changes" => some, "cursor" => cursor}))
            if some != [], do: send(test, {:gave, cursor})

          :closed ->
            :ok

          :status ->
            HTTP.respond(socket, 500, [], "no, #{request.headers["authorization"]}")

          :not_http ->
            HTTP.chunk(socket, "what #{request.headers["authorization"]}\r\n\r\n")

          {:body, body} ->
            HTTP.respond(socket, 200, [], body)
        end
      end)

    %{graph: graph, port: port, name: :"graph_test_#{System.unique_integer([:positive])}"}
  end

  defp number("0-" <> n), do: String.to_integer(n)

  defp add(ctx, ids, more \\ %{}) do
    Agent.update(ctx.graph, fn %{changes: changes} = g ->
      new =
        for {id, i} <- Enum.with_index(List.wrap(ids), length(changes) + 1) do
          Map.merge(
            %{
              "cursor" => "0-#{i}",
              "seq" => i,
              "at" => "2026-12-23T10:00:00Z",
              "board" => "b",
              "what" => "node",
              "op" => "added",
              "id" => id,
              "data" => %{"type" => "Discrepancy", "name" => "#{id} is late"}
            },
            more
          )
        end

      %{g | changes: changes ++ new}
    end)
  end

  defp mode(ctx, mode), do: Agent.update(ctx.graph, &%{&1 | mode: mode})

  defp session(ctx, more \\ []) do
    loop = [ledger_path: Path.join(ctx.tmp_dir, "ledger.jsonl"), tiers: []]
    start_supervised!({Session, [loop: loop, name: ctx.name] ++ more})
  end

  defp source(ctx, more \\ []) do
    test = self()

    opts = [
      session: ctx.name,
      url: "http://user:pa55word@127.0.0.1:#{ctx.port}/",
      key: fn -> @key end,
      wants: @wants,
      on_cursor: &send(test, {:cursor, &1}),
      quiet: 0,
      pause: 5,
      retry: 5,
      retry_most: 20
    ]

    start_supervised!({Graph, Keyword.merge(opts, more)}, id: make_ref())
  end

  # the events the session has taken
  defp events(ctx) do
    path = Path.join(ctx.tmp_dir, "ledger.jsonl")

    if File.exists?(path),
      do: for(%{"entry" => %{"kind" => "event", "event" => e}} <- Ledger.read(path), do: e),
      else: []
  end

  defp subjects(ctx), do: Enum.map(events(ctx), & &1["subject"])

  defp eventually(fun, tries \\ 1000) do
    cond do
      value = fun.() -> value
      tries == 0 -> flunk("it did not come")
      true -> Process.sleep(5) && eventually(fun, tries - 1)
    end
  end

  # the cursors told so far, up to and with `last`
  defp cursors(last, seen \\ []) do
    assert_receive {:cursor, cursor}, 5000
    seen = [cursor | seen]
    if cursor == last, do: Enum.reverse(seen), else: cursors(last, seen)
  end

  test "an event can carry what the graph says of it, and a class of its own", ctx do
    add(ctx, "old")
    session(ctx, input: %{"class" => "assistant"})
    source(ctx, text: 300, attributes: %{"class" => "graph change"}, quiet: 50, each: 2)
    assert_receive {:cursor, "0-1"}, 5000
    add(ctx, "a")
    cursors("0-2")

    assert [
             %{
               "class" => "graph change",
               "subject" => "a",
               "data" => %{"text" => "**a** owes 1840, at most 300", "name" => "a is late"}
             }
           ] = events(ctx)

    add(ctx, ~w(b c d))
    cursors("0-5")

    assert [_, %{"type" => "graph.changes", "class" => "graph change", "data" => %{"count" => 3, "text" => text}}] =
             events(ctx)

    assert text =~ "**b**" and text =~ "**d**"
  end

  test "what was written with its own key says so, when asked for", ctx do
    session(ctx)
    source(ctx, own: true)
    assert_receive {:cursor, "0-0"}, 5000
    add(ctx, "mine", %{"by" => "me"})
    add(ctx, "theirs", %{"by" => "you"})
    cursors("0-2")
    assert [%{"data" => %{"own" => true}}, %{"subject" => "theirs", "data" => data}] = events(ctx)
    refute is_map_key(data, "own")
  end

  test "an event whose text cannot be had goes without it, and what is not an attribute is refused", ctx do
    change = %{"cursor" => "0-1", "what" => "node", "op" => "added", "id" => "a", "data" => %{"type" => "Discrepancy"}}
    session(ctx)
    test = self()

    {_, port} =
      HTTP.serve(fn request, socket ->
        if request.path =~ "/api/view",
          do: HTTP.respond(socket, 500, [], "no, #{request.headers["authorization"]}"),
          else:
            HTTP.respond(
              socket,
              200,
              [],
              JSON.encode!(%{"changes" => if(request.path =~ "after=0-0", do: [change], else: []), "cursor" => "0-1"})
            )
      end)

    log =
      capture_log(fn ->
        start_supervised!(
          {Graph,
           session: ctx.name,
           url: "http://127.0.0.1:#{port}",
           key: fn -> @key end,
           wants: @wants,
           after: "0-0",
           quiet: 0,
           text: 300,
           on_cursor: &send(test, {:cursor, &1})}
        )

        cursors("0-1")
      end)

    assert [%{"subject" => "a", "data" => data}] = events(ctx)
    refute is_map_key(data, "text")
    assert log =~ "goes without" and not (log =~ @key)

    Process.flag(:trap_exit, true)

    assert {:error, {%ArgumentError{message: ":actions is" <> _}, _}} =
             Graph.start_link(session: ctx.name, url: "http://h", wants: @wants, actions: true)

    for bad <- [%{"source" => "x"}, %{"Class" => "x"}, nil],
        do:
          assert(
            {:error, {%ArgumentError{}, _}} =
              Graph.start_link(session: ctx.name, url: "http://h", wants: @wants, attributes: bad)
          )
  end

  test "what may be done about it is asked for with the text", ctx do
    add(ctx, "old")
    session(ctx)
    source(ctx, text: 300, actions: true, quiet: 50)
    assert_receive {:cursor, "0-1"}, 5000
    add(ctx, "a")
    cursors("0-2")
    assert [%{"data" => %{"text" => text}}] = events(ctx)
    assert text =~ "may be done, with `act`"
  end

  test "a wanted change is an event, and others are not; the cursor is told", ctx do
    add(ctx, "old")
    session(ctx)
    source(ctx)
    # it begins at the end: what was there is not told of
    assert_receive {:cursor, "0-1"}, 5000
    add(ctx, "e", %{"what" => "edge"})
    add(ctx, "i", %{"data" => %{"type" => "Invoice"}})
    add(ctx, "gone", %{"op" => "removed"})
    add(ctx, "d")
    add(ctx, "n", %{"data" => nil})
    cursors("0-6")

    assert [event] = events(ctx)

    assert %{
             "specversion" => "1.0",
             "id" => "0-5",
             "time" => "2026-12-23T10:00:00Z",
             "type" => "graph.node.added",
             "subject" => "d",
             "data" => %{"type" => "Discrepancy", "name" => "d is late", "board" => "b"}
           } = event

    assert event["source"] == "http://127.0.0.1:#{ctx.port}"
    assert_received {:asked, "now", "Bearer " <> @key, :ok}
  end

  test "several wants, each with one or more values", ctx do
    session(ctx)
    wants = [%{"op" => "removed"}, %{"what" => ["edge", "document"], "op" => ["changed"]}]
    source(ctx, after: "0-0", wants: wants)
    add(ctx, "a")
    add(ctx, "b", %{"op" => "removed"})
    add(ctx, "c", %{"what" => "edge", "op" => "changed", "data" => %{"kind" => "about"}})
    cursors("0-3")
    assert subjects(ctx) == ["b", "c"]
    assert Enum.map(events(ctx), & &1["type"]) == ["graph.node.removed", "graph.edge.changed"]
  end

  test "up to :each go one by one, and the cursor follows each", ctx do
    add(ctx, ["a", "b", "c"])
    add(ctx, "i", %{"data" => %{"type" => "Invoice"}})
    session(ctx)
    source(ctx, after: "0-0")
    assert cursors("0-4") == ["0-1", "0-2", "0-4"]
    assert subjects(ctx) == ["a", "b", "c"]
  end

  test "many in one answer are one event: all counted, the first in full", ctx do
    ids = for i <- 1..300, do: "d#{i}"
    add(ctx, ids)
    session(ctx)
    source(ctx, after: "0-0", full: 5)
    assert cursors("0-300") == ["0-300"]

    assert [%{"type" => "graph.changes", "id" => "0-0..0-300", "data" => data} = event] = events(ctx)
    refute Map.has_key?(event, "subject")
    assert %{"count" => 300, "changes" => changes} = data
    assert Enum.map(changes, & &1["subject"]) == Enum.take(ids, 5)

    assert %{"type" => "graph.node.added", "data" => %{"name" => "d1 is late", "board" => "b"}} = hd(changes)
  end

  test "many over several full answers are one event", ctx do
    add(ctx, for(i <- 1..25, do: "d#{i}"))
    session(ctx)
    source(ctx, after: "0-0", quiet: 30, limit: 10)
    cursors("0-25")
    assert [%{"data" => %{"count" => 25, "changes" => changes}}] = events(ctx)
    assert length(changes) == 20
  end

  test "changes that come one at a time, close together, are one event", ctx do
    session(ctx)
    source(ctx, after: "0-0", quiet: 300, each: 1)

    for i <- 1..5 do
      add(ctx, "d#{i}")
      # the next is written once this one has been given, well before the source looks again
      cursor = "0-#{i}"
      assert_receive {:gave, ^cursor}, 5000
    end

    cursors("0-5")
    assert [%{"type" => "graph.changes", "data" => %{"count" => 5}}] = events(ctx)
  end

  test "they are not held for ever, and the cursor stays before them meanwhile", ctx do
    add(ctx, "i", %{"data" => %{"type" => "Invoice"}})
    add(ctx, "d")
    session(ctx)
    source(ctx, after: "0-0", quiet: 60_000, longest: 100)
    # before the event is there, only the cursor before it is told
    assert_receive {:cursor, "0-1"}, 5000
    assert_receive {:cursor, "0-2"}, 5000
    assert subjects(ctx) == ["d"]
  end

  test "what the session refuses is offered again, the same one, and nothing is passed", ctx do
    add(ctx, ["a", "b"])
    session(ctx, limit: {1, 150})

    log =
      capture_log(fn ->
        source(ctx, after: "0-0")
        assert_receive {:cursor, "0-1"}, 5000
        assert subjects(ctx) == ["a"]
        # it does not read on while one waits
        add(ctx, "c")
        assert cursors("0-3") == ["0-2", "0-3"]
      end)

    assert subjects(ctx) == ["a", "b", "c"]
    assert Enum.map(events(ctx), & &1["id"]) == ["0-1", "0-2", "0-3"]
    assert log =~ "an event waits: http://127.0.0.1:#{ctx.port} sent 1 events"
    refute log =~ @key or log =~ "pa55word"
  end

  test "while the session is not there the change waits for it", ctx do
    add(ctx, "a")

    log =
      capture_log(fn ->
        source = source(ctx, after: "0-0")
        assert_receive {:asked, "0-0", _, _}, 5000
        ref = Process.monitor(source)
        refute_receive {:cursor, _}, 100
        refute_received {:DOWN, ^ref, _, _, _}
        session(ctx)
        assert cursors("0-1") == ["0-1"]
      end)

    assert subjects(ctx) == ["a"]
    assert length(String.split(log, "the session is not there")) == 2
    assert log =~ "takes events again"
  end

  test "a graph that is away or talks rubbish is said once, and nothing is lost or told twice", ctx do
    session(ctx)

    bad = [
      :closed,
      :status,
      :not_http,
      {:body, "<html>"},
      {:body, "[1]"},
      {:body, ~s({"changes": 5, "cursor": "0-9"})},
      {:body, ~s({"changes": [{"id": "x"}], "cursor": "0-9"})}
    ]

    add(ctx, "a")

    log =
      capture_log([format: "$message\n"], fn ->
        source = source(ctx, after: "0-0")
        cursors("0-1")
        ref = Process.monitor(source)

        for {mode, i} <- Enum.with_index(bad, 2) do
          mode(ctx, mode)
          add(ctx, "d#{i}")
          # asked more than once while it is so, from the same cursor
          from = "0-#{i - 1}"
          for _ <- 1..3, do: assert_receive({:asked, ^from, _, ^mode}, 5000)
          mode(ctx, :ok)
          assert cursors("0-#{i}") == ["0-#{i}"]
        end

        refute_received {:DOWN, ^ref, _, _, _}
      end)

    assert subjects(ctx) == ["a" | for(i <- 2..8, do: "d#{i}")]
    # by its url, since what other tests log is captured too
    said = fn what -> length(String.split(log, "http://127.0.0.1:#{ctx.port} #{what}")) - 1 end
    assert said.("gives no changes") == length(bad)
    assert said.("answers again") == length(bad)
    refute log =~ @key or log =~ "pa55word"
    refute File.read!(Path.join(ctx.tmp_dir, "ledger.jsonl")) =~ @key
    refute File.read!(Path.join(ctx.tmp_dir, "ledger.jsonl")) =~ "pa55word"
  end

  test "it waits longer each time, up to the most", ctx do
    mode(ctx, :closed)

    capture_log(fn ->
      {us, _} =
        :timer.tc(fn ->
          source(ctx, retry: 20, retry_most: 80)
          for _ <- 1..5, do: assert_receive({:asked, "now", _, _}, 5000)
        end)

      # 20 + 40 + 80 + 80
      assert us >= 220_000
    end)
  end

  test "what is held is given when the graph goes", ctx do
    add(ctx, "a")
    session(ctx)

    capture_log(fn ->
      source(ctx, after: "0-0", quiet: 200, longest: 60_000)
      assert_receive {:asked, "0-0", _, _}, 5000
      mode(ctx, :closed)
      eventually(fn -> subjects(ctx) == ["a"] end)
    end)
  end

  test "a cursor function that fails does not end it", ctx do
    add(ctx, "a")
    session(ctx)

    log =
      capture_log(fn ->
        source(ctx, after: "0-0", on_cursor: fn _ -> raise "no" end)
        eventually(fn -> subjects(ctx) == ["a"] end)
        add(ctx, "b")
        eventually(fn -> subjects(ctx) == ["a", "b"] end)
      end)

    assert log =~ ":on_cursor failed"
  end

  test "options that cannot work are refused when it starts", ctx do
    Process.flag(:trap_exit, true)
    good = [session: ctx.name, url: "http://127.0.0.1:1", wants: @wants]

    for bad <- [
          [url: "https://x"],
          [wants: []],
          [wants: [%{"kind" => "node"}]],
          [wants: [%{"op" => []}]],
          [key: "text"],
          [limit: 9000],
          [each: -1],
          [quiet: "2"],
          [quite: 1]
        ] do
      capture_log(fn -> assert {:error, {%ArgumentError{}, _}} = Graph.start_link(Keyword.merge(good, bad)) end)
    end
  end
end
