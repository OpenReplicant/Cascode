defmodule Cascode.BoardTest do
  use ExUnit.Case, async: true
  import ExUnit.CaptureLog
  alias Cascode.{Board, Event}
  alias Cascode.Board.{Rule, State}

  # stands where a session does
  defmodule Session do
    use GenServer
    def start_link(test), do: GenServer.start_link(__MODULE__, test)
    @impl true
    def init(test), do: {:ok, %{test: test, answers: []}}
    @impl true
    def handle_call({:answers, answers}, _, s), do: {:reply, :ok, %{s | answers: answers}}
    def handle_call({:event, _, _, _}, _, %{answers: [a | rest]} = s), do: {:reply, a, %{s | answers: rest}}

    def handle_call({:event, event, _, _}, _, s) do
      send(s.test, {:event, event})
      {:reply, {:ok, 1}, s}
    end
  end

  @rule %{
    "where" => [
      %{"as" => "invoice", "type" => "Invoice", "when" => %{"field" => "props.status", "eq" => "late"}},
      %{"as" => "customer", "of" => "invoice", "link" => "billed_to"},
      %{
        "as" => "complaint",
        "of" => "customer",
        "link" => "raised_by",
        "way" => "in",
        "type" => "Complaint",
        "when" => %{"field" => "props.status", "eq" => "open"}
      }
    ],
    "give" => %{
      "type" => "invoice.unhappy",
      "data" => %{"text" => "{invoice.name} of {invoice.amount} is late; {customer.name} says: {complaint.name}"}
    },
    "over" => %{"type" => "invoice.settled", "data" => %{"text" => "{invoice.name} is settled"}}
  }

  @quiet %{
    "where" => [
      %{"as" => "invoice", "type" => "Invoice"},
      %{"as" => "payment", "of" => "invoice", "link" => "pays", "way" => "in", "none" => true}
    ],
    "give" => %{"type" => "invoice.unpaid"}
  }

  defp invoice(more \\ %{}),
    do: %{"type" => "Invoice", "key" => "7", "name" => "Invoice 7", "props" => Map.merge(%{"amount" => 1840}, more)}

  defp customer, do: %{"type" => "Customer", "key" => "ada", "name" => "Ada"}

  defp complaint(status \\ "open"),
    do: %{"type" => "Complaint", "key" => "c1", "name" => "It never came", "props" => %{"status" => status}}

  defp billed, do: %{"source" => ["Invoice", "7"], "relation" => "billed_to", "target" => ["Customer", "ada"]}
  defp raised, do: %{"source" => ["Complaint", "c1"], "relation" => "raised_by", "target" => ["Customer", "ada"]}

  defp board(opts) do
    session = start_supervised!({Session, self()})
    board = start_supervised!({Board, [to: session] ++ opts})
    {board, session}
  end

  defp nodes(board, nodes), do: Board.add(board, %{"nodes" => nodes})
  defp edges(board, edges), do: Board.add(board, %{"edges" => edges})

  # everything that was sent has come once the board has answered and its outbox has nothing on its way
  defp none, do: refute_receive({:event, _}, 50)

  defp change(what, op, id, data),
    do: Event.new("graph.#{what}.#{op}", "http://graph", data, %{"subject" => id})

  describe "a rule" do
    test "tells whatever came last, once, and when it is over" do
      steps = [
        &nodes(&1, [invoice(%{"status" => "late"})]),
        &nodes(&1, [complaint()]),
        &edges(&1, [billed()]),
        &edges(&1, [raised()])
      ]

      for {last, i} <- Enum.with_index(steps) do
        {board, _} = board(rules: %{"unhappy" => @rule})
        # both are there, but not yet late and not yet open, so that the links can come before
        :ok = nodes(board, [customer(), invoice(%{"status" => "sent"}), complaint("closed")])
        for step <- List.delete_at(steps, i), do: :ok = step.(board)
        none()
        :ok = last.(board)
        assert_receive {:event, %{"type" => "invoice.unhappy", "source" => "board", "subject" => "Invoice:7"} = e}
        assert e["data"]["text"] == "Invoice 7 of 1840 is late; Ada says: It never came"
        refute is_map_key(e, "untrusted")

        :ok = nodes(board, [invoice(%{"reminded" => 2})])
        none()
        :ok = nodes(board, [complaint("closed")])
        assert_receive {:event, %{"type" => "invoice.settled", "data" => %{"text" => "Invoice 7 is settled"}}}
        :ok = nodes(board, [complaint()])
        assert_receive {:event, %{"type" => "invoice.unhappy"}}
        :ok = Board.remove(board, "Customer:ada")
        assert_receive {:event, %{"type" => "invoice.settled"}}
        none()
        stop_supervised!(Board)
        stop_supervised!(Session)
      end
    end

    test "can want that there is none of something" do
      {board, _} = board(rules: %{"unpaid" => @quiet})
      paid = %{"type" => "Payment", "key" => "p"}
      pays = %{"source" => ["Payment", "p"], "relation" => "pays", "target" => ["Invoice", "7"]}
      # what is written together is looked at together
      :ok = Board.add(board, %{"nodes" => [invoice(), paid], "edges" => [pays]})
      none()
      :ok = Board.remove(board, "Payment:p")
      assert_receive {:event, %{"type" => "invoice.unpaid"}}
    end

    test "says when strangers wrote some of it" do
      {board, _} = board(rules: %{"unhappy" => @rule})

      :ok =
        Board.add(board, %{"nodes" => [customer(), invoice(%{"status" => "late"})], "edges" => [billed()]})

      :ok = Board.add(board, %{"untrusted" => true, "nodes" => [complaint()]})
      # a later word of our own does not make it ours
      :ok = nodes(board, [complaint()])
      :ok = edges(board, [raised()])
      assert_receive {:event, %{"type" => "invoice.unhappy", "untrusted" => true}}
    end

    test "is changed while the board runs, and tells only of what is new" do
      {board, _} = board(rules: %{})
      :ok = nodes(board, [invoice()])
      :ok = Board.rules(board, %{"unpaid" => @quiet})
      :ok = nodes(board, [%{invoice() | "key" => "8"}])
      assert_receive {:event, %{"subject" => "Invoice:8"}}
      none()
    end

    test "that is wrong is refused, and says why" do
      wrong = fn where -> Rule.check!(%{"r" => %{@rule | "where" => where}}) end
      [first | _] = @rule["where"]
      assert_raise ArgumentError, ~r/`type` or a `when`/, fn -> wrong.([%{"as" => "a"}]) end

      assert_raise ArgumentError, ~r/is called "b"/, fn ->
        wrong.([first, %{"as" => "c", "of" => "b", "link" => "x"}])
      end

      assert_raise ArgumentError, ~r/no condition/, fn -> wrong.([%{first | "when" => %{"field" => "a"}}]) end
      assert_raise ArgumentError, ~r/`where`, `give`/, fn -> Rule.check!(%{"r" => Map.put(@rule, "more", 1)}) end
    end
  end

  test "random writes in random order: a rule has said the same as looking at everything" do
    :rand.seed(:exsss, {1, 2, 3})

    for _ <- 1..60 do
      {:ok, board} = Board.start_link(rules: %{"r" => @rule, "q" => @quiet}, to: [])
      ids = for t <- ~w(Invoice Customer Complaint Payment), n <- 1..3, do: {t, "#{n}"}

      for _ <- 1..60 do
        {t, k} = Enum.random(ids)

        case :rand.uniform(6) do
          1 ->
            Board.remove(board, "#{t}:#{k}")

          n when n < 4 ->
            node = %{"type" => t, "key" => k, "props" => %{"status" => Enum.random(~w(late open sent))}}
            :ok = Board.add(board, %{"nodes" => [node]})

          _ ->
            {relation, from, to} =
              Enum.random([
                {"billed_to", "Invoice", "Customer"},
                {"raised_by", "Complaint", "Customer"},
                {"pays", "Payment", "Invoice"}
              ])

            a = "#{from}:#{:rand.uniform(3)}"
            b = "#{to}:#{:rand.uniform(3)}"

            if :rand.uniform(3) == 1,
              do: Board.remove(board, "#{a} #{relation} #{b}"),
              else: :ok = Board.add(board, %{"edges" => [%{"source" => a, "relation" => relation, "target" => b}]})
        end

        s = :sys.get_state(board)

        for {name, rule} <- s.rules do
          all = for {id, _} <- s.state.nodes, Rule.found(rule, s.state, id), do: id
          assert Enum.sort(Map.keys(s.so[name])) == Enum.sort(all)
        end
      end

      GenServer.stop(board)
    end
  end

  describe "what comes from a Graphboard" do
    test "is held as it is there" do
      {:ok, board} = Board.start_link([])
      send_ = &Cascode.Session.event(board, &1)

      {:ok, _} = send_.(change("edge", "added", "e1", %{"source" => "a", "relation" => "knows", "target" => "b"}))
      {:ok, _} = send_.(change("node", "added", "a", %{"type" => "Person", "name" => "Ada", "status" => "confirmed"}))
      {:ok, _} = send_.(change("node", "added", "b", %{"type" => "Person", "name" => "Bo", "props" => %{"age" => 9}}))
      {:ok, _} = send_.(change("document", "added", "d", %{"title" => "x"}))
      assert %{things: 2, links: 1} = Board.size(board)
      assert Board.text(board, "a") == "- Person Ada\n  knows -> Person Bo\n- Person Bo\n  age: 9"

      # as it is there now: a property that has gone there goes here
      {:ok, _} = send_.(change("node", "changed", "b", %{"type" => "Person", "name" => "Bob"}))
      assert %{"nodes" => [%{"name" => "Bob", "props" => props}], "edges" => []} = Board.around(board, "b", 0)
      assert props == %{}

      {:ok, _} = send_.(change("edge", "changed", "e1", %{"status" => "retired"}))
      {:ok, _} = send_.(change("node", "changed", "a", %{"type" => "Person", "status" => "retired"}))
      # of what is removed only the kind is told
      {:ok, _} = send_.(change("node", "removed", "b", %{"type" => "Person"}))
      assert %{things: 0, links: 0} = Board.size(board)
    end

    test "is refused when some of it was only counted" do
      {:ok, board} = Board.start_link([])
      one = change("node", "added", "a", %{"type" => "Person"})
      many = &Event.new("graph.changes", "g", %{"count" => &1, "changes" => [one]})
      assert {:error, "only 1 of 2" <> _} = Cascode.Session.event(board, many.(2))
      assert {:ok, _} = Cascode.Session.event(board, many.(1))
      assert %{things: 1} = Board.size(board)
    end
  end

  test "other events are read by a function, or refused" do
    {:ok, board} = Board.start_link([])
    tick = Event.new("order.placed", "shop", %{"order" => "4"}, %{"untrusted" => true})
    assert {:error, "not a change of a graph" <> _} = Cascode.Session.event(board, tick)

    read = fn
      %{"type" => "order.placed", "data" => %{"order" => key}} -> %{"nodes" => [%{"type" => "Order", "key" => key}]}
      _ -> nil
    end

    {:ok, board} = Board.start_link(read: read)
    assert {:ok, _} = Cascode.Session.event(board, tick)
    assert {:ok, _} = Cascode.Session.event(board, Event.new("tick", "timer"))
    assert [%{"o" => [%{"key" => "4", "untrusted" => true}]}] = Board.find(board, [%{"as" => "o", "type" => "Order"}])
  end

  test "a write is all or nothing, and one that says nothing new tells nobody" do
    {:ok, board} = Board.start_link([])
    :ok = Board.subscribe(board)
    assert {:error, "there is no Customer ada"} = Board.add(board, %{"nodes" => [invoice()], "edges" => [billed()]})
    assert {:error, _} = Board.add(board, %{"nodes" => [%{"key" => "x"}]})
    assert {:error, _} = Board.add(board, %{"nodes" => "x"})
    assert %{things: 0} = Board.size(board)

    :ok = nodes(board, [invoice()])
    assert_receive {Board, ^board, [%{"op" => "added", "what" => "node", "id" => "Invoice:7"}]}
    :ok = nodes(board, [invoice()])
    refute_receive {Board, _, _}, 20
  end

  test "it is asked by pattern, and gives its links to a library" do
    {:ok, board} = Board.start_link([])
    :ok = nodes(board, [invoice(%{"status" => "late"}), customer(), complaint()])
    :ok = edges(board, [billed(), raised()])

    assert [%{"invoice" => [%{"key" => "7"}], "customer" => [%{"name" => "Ada"}], "complaint" => [_]}] =
             Board.find(board, @rule["where"])

    assert {:error, _} = Board.find(board, [])

    assert Enum.sort(Board.edges(board)) == [
             {"Complaint:c1", "Customer:ada", label: "raised_by"},
             {"Invoice:7", "Customer:ada", label: "billed_to"}
           ]
  end

  test "of two links that say the same, one is left when the other goes" do
    {:ok, s, _} = State.add(State.new(), %{"nodes" => [invoice(), customer()], "edges" => [billed()]})
    {:ok, s, _} = State.add(s, %{"edges" => [Map.put(billed(), "id", "again")]})
    {:ok, s, _} = State.remove(s, "again")
    assert State.along(s, ["Invoice:7"], "billed_to", :out) == ["Customer:ada"]
    {:ok, s, _} = State.remove(s, "Invoice:7 billed_to Customer:ada")
    assert State.along(s, ["Invoice:7"], "billed_to", :out) == []
  end

  describe "forgetting" do
    test "takes the oldest when there are too many, and no rule tells of it" do
      {board, _} = board(most: 10, rules: %{"unpaid" => @quiet})
      pay = %{"type" => "Payment", "key" => "p"}
      pays = %{"source" => ["Payment", "p"], "relation" => "pays", "target" => ["Invoice", "7"]}
      :ok = Board.add(board, %{"nodes" => [pay, invoice()], "edges" => [pays]})
      # the invoice is still in use, the payment is not
      for n <- 1..8, do: :ok = nodes(board, [%{"type" => "Note", "key" => "#{n}"}, invoice(%{"n" => n})])
      :ok = nodes(board, [%{"type" => "Note", "key" => "9"}])
      assert %{things: 9, links: 0} = Board.size(board)
      assert [_] = Board.find(board, [%{"as" => "i", "type" => "Invoice"}])
      assert [] = Board.find(board, [%{"as" => "p", "type" => "Payment"}])
      none()
    end

    test "takes what was not touched for so long" do
      {:ok, board} = Board.start_link(keep_ms: 60)
      :ok = Board.subscribe(board)
      :ok = nodes(board, [invoice()])
      assert_receive {Board, _, [%{"op" => "removed", "forgotten" => true}]}, 500
      assert %{things: 0} = Board.size(board)
    end
  end

  test "a session that is slow gets it later, in order; one that refuses it is not asked again" do
    {board, session} = board(rules: %{"unpaid" => @quiet})
    :ok = GenServer.call(session, {:answers, [{:error, {:too_many, "wait"}}, {:error, "it does not fit"}]})

    log =
      capture_log(fn ->
        :ok = nodes(board, for(n <- 1..3, do: %{"type" => "Invoice", "key" => "#{n}"}))
        assert_receive {:event, %{"subject" => "Invoice:2"}}, 2_000
        assert_receive {:event, %{"subject" => "Invoice:3"}}
      end)

    assert log =~ "it does not fit"
  end
end
