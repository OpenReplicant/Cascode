defmodule Cascode.Board.KeepTest do
  use ExUnit.Case, async: true
  import ExUnit.CaptureLog
  alias Cascode.{Board, HTTP, JSON}
  alias Cascode.Board.{Keep, State}

  @key "k3y-not-for-logs"

  # A Graphboard that merges what is added, as the real one does, and tells the test of each request. `mode` is what goes wrong; it knows no `Odd`
  setup do
    graph = start_supervised!({Agent, fn -> %{nodes: %{}, edges: %{}, mode: :ok} end}, id: :graph)
    test = self()

    {_, port} =
      HTTP.serve(fn request, socket ->
        path = URI.parse(request.path)
        true = request.headers["authorization"] == "Bearer #{@key}"

        {status, answer} =
          case {Agent.get(graph, & &1.mode), request.method, path.path} do
            {:away, _, _} ->
              {503, %{}}

            {:old, "GET", "/api/boards/context/json"} ->
              {404, %{}}

            {_, "POST", "/api/add"} ->
              batch = JSON.decode!(request.body)
              added = add(graph, batch)
              send(test, {:added, elem(added, 0), batch})
              added

            {mode, "GET", "/api/boards"} ->
              {200,
               if(mode == :old or whole(graph)["nodes"] != [], do: [%{"name" => "context", "id" => "b"}], else: [])}

            {_, "GET", "/api/boards/context/json"} ->
              case whole(graph) do
                %{"nodes" => []} -> {404, %{}}
                whole -> {200, whole}
              end
          end

        HTTP.respond(socket, status, [], JSON.encode!(answer))
      end)

    %{
      graph: graph,
      opts: [
        url: "http://127.0.0.1:#{port}",
        key: fn -> @key end,
        into: "context",
        every: 10,
        retry: 10,
        retry_most: 40
      ]
    }
  end

  defp add(graph, batch) do
    nodes = batch["nodes"] || []

    if Enum.any?(nodes, &(&1["type"] == "Odd")) do
      {400, %{"error" => "no such kind"}}
    else
      Agent.get_and_update(graph, fn g ->
        g =
          Enum.reduce(nodes, g, fn n, g ->
            old = g.nodes[[n["type"], n["key"]]] || %{"id" => uuid(), "props" => %{}}
            node = old |> Map.merge(n) |> Map.put("props", Map.merge(old["props"], n["props"] || %{}))
            put_in(g.nodes[[n["type"], n["key"]]], node)
          end)

        {edges, missing} =
          Enum.split_with(
            batch["edges"] || [],
            &Enum.all?([&1["source"], &1["target"]], fn e -> is_binary(e) or is_map_key(g.nodes, e) end)
          )

        g =
          Enum.reduce(
            edges,
            g,
            &put_in(&2.edges[{&1["source"], &1["relation"], &1["target"]}], Map.put(&1, "id", uuid()))
          )

        {{200, %{"missing" => Enum.map(missing, & &1["source"])}}, g}
      end)
    end
  end

  defp whole(graph) do
    g = Agent.get(graph, & &1)
    %{"nodes" => there(g.nodes), "edges" => there(g.edges)}
  end

  defp there(all), do: for({_, it} <- all, it["status"] != "retired", do: it)
  defp uuid, do: "00000000-0000-4000-8000-" <> String.pad_leading("#{System.unique_integer([:positive])}", 12, "0")
  defp mode(ctx, mode), do: Agent.update(ctx.graph, &%{&1 | mode: mode})
  defp saved(ctx, type, key), do: Agent.get(ctx.graph, & &1.nodes[[type, key]])

  defp start(ctx, more \\ [], board \\ []) do
    n = System.unique_integer([:positive])
    board = start_supervised!({Board, board}, id: {:board, n})
    keep = start_supervised!({Keep, ctx.opts |> Keyword.merge(more) |> Keyword.put(:board, board)}, id: {:keep, n})
    %{board: board, keep: keep, n: n}
  end

  defp stop(%{n: n}), do: for(what <- [:keep, :board], do: stop_supervised!({what, n}))
  defp node(type, key, props \\ %{}), do: %{"type" => type, "key" => key, "name" => "#{type} #{key}", "props" => props}
  defp link(a, relation, b), do: %{"source" => a, "relation" => relation, "target" => b}

  test "what is written on the board is in the graph, and on the next board", ctx do
    one = start(ctx)

    :ok =
      Board.add(one.board, %{
        "nodes" => [node("Invoice", "7", %{"status" => "late", "amount" => 3}), node("Customer", "ada")],
        "edges" => [Map.put(link(["Invoice", "7"], "billed_to", ["Customer", "ada"]), "props", %{"weight" => 0.5})]
      })

    :ok = Keep.flush(one.keep)
    assert %{"props" => %{"status" => "late", "amount" => 3}, "status" => "confirmed"} = saved(ctx, "Invoice", "7")

    # only what changed is sent, and what is taken away is retired
    flushed()
    :ok = Board.add(one.board, %{"nodes" => [node("Invoice", "7", %{"status" => "paid"}), node("Invoice", "8")]})
    :ok = Keep.flush(one.keep)
    sent = for %{"nodes" => nodes} <- flushed(), %{"key" => "7"} = n <- nodes, do: n["props"]
    assert sent == [%{"status" => "paid"}]
    :ok = Board.remove(one.board, "Invoice:8")
    :ok = Keep.flush(one.keep)
    assert %{"status" => "retired"} = saved(ctx, "Invoice", "8")
    stop(one)

    two = start(ctx)
    :ok = Keep.flush(two.keep)
    assert %{things: 2, links: 1} = Board.size(two.board)

    assert %{
             "nodes" => [_, %{"id" => "Invoice:7", "props" => %{"status" => "paid", "amount" => 3}}],
             "edges" => [%{"props" => %{"weight" => 0.5}}]
           } =
             Board.around(two.board, "Invoice:7")

    # nothing that was loaded is sent back
    flushed()
    :ok = Keep.flush(two.keep)
    assert flushed() == []
  end

  test "a removed thing takes its links with it, and a link that came before its things is written once they are there",
       ctx do
    a = start(ctx)
    :ok = Board.add(a.board, %{"edges" => [%{"source" => "Task:1", "relation" => "part_of", "target" => "Task:2"}]})
    :ok = Board.add(a.board, %{"nodes" => [node("Task", "1")]})
    :ok = Keep.flush(a.keep)
    assert whole(ctx.graph)["edges"] == []
    :ok = Board.add(a.board, %{"nodes" => [node("Task", "2")]})
    :ok = Keep.flush(a.keep)
    assert [%{"source" => ["Task", "1"], "target" => ["Task", "2"]}] = whole(ctx.graph)["edges"]
    :ok = Board.remove(a.board, "Task:1")
    :ok = Keep.flush(a.keep)
    assert %{"edges" => [], "nodes" => [%{"key" => "2"}]} = whole(ctx.graph)
  end

  test "only the kinds asked for are kept, and what the board forgot stays", ctx do
    a = start(ctx, [types: ["Task"]], most: 10)

    :ok =
      Board.add(a.board, %{
        "nodes" => [node("Task", "1"), node("Mood", "1")],
        "edges" => [link(["Task", "1"], "in", ["Mood", "1"])]
      })

    :ok = Board.add(a.board, %{"nodes" => for(n <- 2..12, do: node("Task", "#{n}"))})
    assert %{things: things} = Board.size(a.board)
    assert things < 12
    :ok = Keep.flush(a.keep)
    assert %{"nodes" => nodes, "edges" => []} = whole(ctx.graph)
    assert length(nodes) == 12
    assert saved(ctx, "Mood", "1") == nil
  end

  test "it waits for a graph that is away, says so once, and the board goes on", ctx do
    log =
      capture_log(fn ->
        mode(ctx, :away)
        a = start(ctx)
        for n <- 1..50, do: :ok = Board.add(a.board, %{"nodes" => [node("Task", "1", %{"n" => n})]})
        assert {:error, "it answered 503"} = Keep.flush(a.keep)
        Process.sleep(100)
        mode(ctx, :ok)
        assert_receive {:added, 200, %{"nodes" => [%{"props" => %{"n" => 50}}]}}, 1_000
        refute_receive {:added, _, _}, 50
        # and once more later on
        mode(ctx, :away)
        :ok = Board.add(a.board, %{"nodes" => [node("Task", "2")]})
        Process.sleep(50)
        mode(ctx, :ok)
        assert_receive {:added, 200, %{"nodes" => [%{"key" => "2"}]}}, 1_000
      end)

    assert length(String.split(log, "It is tried again")) == 3
    refute log =~ @key
  end

  test "a kind that the graph does not know is left out and named, and the rest is written", ctx do
    log =
      capture_log(fn ->
        a = start(ctx)
        :ok = Board.add(a.board, %{"nodes" => [node("Odd", "secret words") | for(n <- 1..9, do: node("Task", "#{n}"))]})
        :ok = Keep.flush(a.keep)
      end)

    assert length(whole(ctx.graph)["nodes"]) == 9
    assert log =~ "it refused a Odd (400)"
    refute log =~ "secret words"
  end

  test "a Graphboard that is too old to load from is not taken for an empty one", ctx do
    mode(ctx, :old)
    a = start(ctx)
    assert {:error, "it cannot give a whole board" <> _} = Keep.flush(a.keep)
  end

  test "what is left is sent at the end", ctx do
    a = start(ctx, every: 60_000)
    :ok = Keep.flush(a.keep)
    :ok = Board.add(a.board, %{"nodes" => [node("Task", "1")]})
    stop(a)
    assert saved(ctx, "Task", "1")
  end

  test "a board that crashed is loaded again, with what strangers wrote still marked", ctx do
    name = :"kept_#{System.unique_integer([:positive])}"

    start_supervised!(%{
      id: :both,
      type: :supervisor,
      start:
        {Supervisor, :start_link,
         [[{Board, name: name}, {Keep, [board: name, name: :"#{name}_keep"] ++ ctx.opts}], [strategy: :rest_for_one]]}
    })

    :ok = Board.add(name, %{"untrusted" => true, "nodes" => [node("Mail", "1", %{"text" => "hi"})]})
    :ok = Keep.flush(:"#{name}_keep")
    assert %{"status" => "provisional"} = saved(ctx, "Mail", "1")
    old = Process.whereis(name)

    capture_log(fn ->
      Process.exit(old, :kill) &&
        until(fn -> Process.whereis(name) not in [nil, old] and Board.size(name).things == 1 end)
    end)

    assert %{"nodes" => [%{"untrusted" => true, "props" => props}]} = Board.around(name, "Mail:1")
    assert props == %{"text" => "hi"}
  end

  # stands where a session does
  defmodule Session do
    use GenServer
    def start_link(test), do: GenServer.start_link(__MODULE__, test)
    @impl true
    def init(test), do: {:ok, test}
    @impl true
    def handle_call({:event, event, _, _}, _, test), do: send(test, {:event, event}) && {:reply, {:ok, 1}, test}
  end

  test "an expectation goes on over a restart from when it began, and what was told is not told again", ctx do
    rule = %{
      "where" => [
        %{"as" => "question", "type" => "Question"},
        %{"as" => "answer", "of" => "question", "link" => "answers", "way" => "in", "none" => true}
      ],
      "for_ms" => 600,
      "give" => %{"type" => "missed", "data" => %{"text" => "{question.name}", "ms" => "{so.ms}"}},
      "in_time" => %{"type" => "met"}
    }

    noticed = %{"where" => [%{"as" => "q", "type" => "Question"}], "give" => %{"type" => "asked"}}
    session = start_supervised!({Session, self()})
    board = [to: session, rules: %{"answered" => rule, "asked" => noticed}]
    one = start(ctx, [], board)
    :ok = Board.add(one.board, %{"nodes" => [node("Question", "1")]})
    assert_receive {:event, %{"type" => "asked"}}
    :ok = Keep.flush(one.keep)
    assert %{"props" => %{"_waits" => %{"answered" => _}}} = saved(ctx, "Question", "1")
    stop(one)
    Process.sleep(300)

    two = start(ctx, [], board)
    :ok = Keep.flush(two.keep)
    refute Board.text(two.board, "Question:1") =~ "_waits"
    assert_receive {:event, %{"type" => "missed", "data" => %{"ms" => ms}}}, 500
    assert String.to_integer("#{ms}") in 600..800
    :ok = Keep.flush(two.keep)
    assert %{"props" => %{"_waits" => waits}} = saved(ctx, "Question", "1")
    assert waits == %{}
    stop(two)

    three = start(ctx, [], board)
    :ok = Keep.flush(three.keep)
    refute_receive {:event, _}, 700
  end

  test "one that ran out while nothing ran is told at once, and one that is answered after the restart is met", ctx do
    rule = fn ms ->
      %{
        "where" => [
          %{"as" => "q", "type" => "Question"},
          %{"as" => "a", "of" => "q", "link" => "answers", "way" => "in", "none" => true}
        ],
        "for_ms" => ms,
        "give" => %{"type" => "missed"},
        "in_time" => %{"type" => "met"}
      }
    end

    session = start_supervised!({Session, self()})
    one = start(ctx, [], rules: %{"short" => rule.(150), "long" => rule.(60_000)}, to: session)
    :ok = Board.add(one.board, %{"nodes" => [node("Question", "1")]})
    :ok = Keep.flush(one.keep)
    stop(one)
    Process.sleep(200)
    two = start(ctx, [], rules: %{"short" => rule.(150), "long" => rule.(60_000)}, to: session)
    :ok = Keep.flush(two.keep)
    assert_receive {:event, %{"type" => "missed"}}, 100

    :ok =
      Board.add(two.board, %{
        "nodes" => [node("Answer", "1")],
        "edges" => [link(["Answer", "1"], "answers", ["Question", "1"])]
      })

    assert_receive {:event, %{"type" => "met"}}
    refute_receive {:event, _}, 50
  end

  test "what is on the board before it is loaded is newer than what was saved", ctx do
    add(ctx.graph, %{"nodes" => [node("Task", "1", %{"state" => "old", "size" => 3})]})
    mode(ctx, :away)

    capture_log(fn ->
      a = start(ctx)
      :ok = Board.add(a.board, %{"nodes" => [node("Task", "1", %{"state" => "new"})]})
      mode(ctx, :ok)
      :ok = Keep.flush(a.keep)
      assert %{"nodes" => [%{"props" => %{"state" => "new", "size" => 3}}]} = Board.around(a.board, "Task:1")
      assert %{"state" => "new", "size" => 3} = saved(ctx, "Task", "1")["props"]
    end)
  end

  describe "a thing that a graph gives an id of its own" do
    @a "00000000-0000-4000-8000-00000000000a"
    @b "00000000-0000-4000-8000-00000000000b"
    @l "00000000-0000-4000-8000-00000000000c"

    defp told(s, what, op, id, data) do
      {:ok, s, changes} = State.apply(s, %{"type" => "graph.#{what}.#{op}", "subject" => id, "data" => data})
      {s, changes}
    end

    test "is the one that was written here, and so is a link" do
      {:ok, s, _} =
        State.add(State.new(), %{
          "nodes" => [node("T", "1", %{"n" => 2}), node("T", "2")],
          "edges" => [link(["T", "1"], "r", ["T", "2"])]
        })

      # its own words, an older state among them, change nothing
      {s, []} = told(s, "node", "added", @a, Map.put(node("T", "1", %{"n" => 1}), "own", true))
      {s, []} = told(s, "node", "added", @b, Map.put(node("T", "2"), "own", true))
      {s, []} = told(s, "edge", "added", @l, Map.put(link(@a, "r", @b), "own", true))
      # and what others say of it reaches it
      {s, [%{"op" => "changed", "id" => "T:1"}]} = told(s, "node", "changed", @a, node("T", "1", %{"n" => 3}))

      {s, [%{"op" => "changed", "was" => _}]} =
        told(s, "edge", "changed", @l, Map.put(link(@a, "r", @b), "props", %{"weight" => 1}))

      {s, [%{"data" => %{"source" => "T:2", "target" => "T:1"}}]} = told(s, "edge", "added", "l2", link(@b, "back", @a))
      assert {map_size(s.nodes), map_size(s.links)} == {2, 2}
      {s, gone} = told(s, "node", "removed", @a, node("T", "1"))
      assert length(gone) == 3
      assert {s.also, s.others} == {%{@b => "T:2"}, %{"T:2" => [@b]}}
      # what was written here and is gone does not come back by its echo
      {s, []} = told(s, "node", "added", @a, Map.put(node("T", "1"), "own", true))
      assert map_size(s.nodes) == 1
    end

    test "takes over the links that came before it" do
      {s, _} = told(State.new(), "edge", "added", @l, link(@a, "r", @b))
      {:ok, s, _} = State.add(s, %{"nodes" => [node("T", "1")]})
      {s, _} = told(s, "node", "added", @a, node("T", "1"))
      assert %{"edges" => [], "nodes" => [_]} = State.around(s, ["T:1"], 0)
      assert State.along(s, ["T:1"], "r", :out) == [@b]
    end

    test "stays apart from another of the same type and key on another board of the graph" do
      {s, _} = told(State.new(), "node", "added", @a, node("T", "1"))
      {s, _} = told(s, "node", "added", @b, node("T", "1"))
      assert map_size(s.nodes) == 2
    end
  end

  defp flushed do
    receive do
      {:added, _, batch} -> [batch | flushed()]
    after
      0 -> []
    end
  end

  defp until(fun, n \\ 200) do
    cond do
      fun.() -> :ok
      n == 0 -> flunk("it did not come")
      true -> Process.sleep(10) && until(fun, n - 1)
    end
  end
end
