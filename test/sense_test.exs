defmodule Cascode.SenseTest do
  use ExUnit.Case, async: true
  import ExUnit.CaptureLog
  alias Cascode.{Board, HTTP, Sense, Session}

  @new %{
    "where" => [%{"as" => "message", "type" => "Message"}],
    "give" => %{"type" => "message.new", "data" => %{"text" => "{message.text}"}}
  }
  @angry %{
    "where" => [
      %{"as" => "message", "type" => "Message"},
      %{
        "as" => "mood",
        "of" => "message",
        "link" => "mood",
        "when" => %{"all" => [%{"field" => "name", "eq" => "angry"}, %{"field" => "props.sure", "gt" => 0.7}]}
      }
    ],
    "give" => %{"type" => "message.angry", "data" => %{"text" => "{message.key} is angry"}}
  }

  # the model says what `says` holds, and the test is told what it was asked
  setup do
    test = self()
    says = start_supervised!({Agent, fn -> ~s({"action": "angry", "confidence": 0.8}) end})

    {_, port} =
      HTTP.serve(fn request, socket ->
        send(test, {:asked, JSON.decode!(request.body)["messages"]})
        message = %{"role" => "assistant", "content" => Agent.get(says, & &1)}
        body = JSON.encode!(%{"choices" => [%{"message" => message, "finish_reason" => "stop"}]})
        HTTP.respond(socket, 200, [{"content-type", "application/json"}], body)
      end)

    path = Path.join(System.tmp_dir!(), "cascode-sense-#{System.unique_integer([:positive])}.jsonl")
    on_exit(fn -> File.rm(path) end)
    n = System.unique_integer([:positive])
    [board, sense] = for w <- ~w(board mood), do: :"#{w}_#{n}"

    opts = [
      name: sense,
      board: board,
      sense: "mood",
      asks: "How does the writer feel?",
      labels: %{"angry" => "complains", "calm" => "anything else"},
      ledger_path: path,
      tiers: [
        {Cascode.Tier.RuleMatch,
         rules: [
           %{"when" => %{"field" => "data.text", "matches" => "thanks"}, "action" => "calm", "confidence" => 0.9}
         ]}
      ],
      model: [tools: [], gateway: "http://127.0.0.1:#{port}/v1", model: "m/small", local: ["m"]]
    ]

    %{board: board, sense: sense, opts: opts, says: says, path: path}
  end

  defp start(ctx, rules \\ %{"new" => @new}) do
    start_supervised!({Board, name: ctx.board, to: ctx.sense, rules: rules}, id: :board)
    start_supervised!({Sense, ctx.opts})
    Board.subscribe(ctx.board)
  end

  defp message(ctx, key, text, more \\ %{}) do
    node = %{"type" => "Message", "key" => key, "props" => %{"text" => text}}
    :ok = Board.add(ctx.board, Map.merge(%{"nodes" => [node]}, more))
  end

  defp sensed(ctx, key) do
    where = [
      %{"as" => "m", "type" => "Message", "when" => %{"field" => "key", "eq" => key}},
      %{"as" => "s", "of" => "m", "link" => "mood"}
    ]

    for %{"s" => [node]} <- Board.find(ctx.board, where), do: node
  end

  defp until(f, n \\ 200) do
    cond do
      v = f.() -> v
      n == 0 -> flunk("it did not happen")
      true -> Process.sleep(10) && until(f, n - 1)
    end
  end

  defp told(ctx, key), do: until(fn -> List.first(sensed(ctx, key)) end)

  test "the cheapest level that knows tells it, and the model is asked only about the rest", ctx do
    start(ctx)
    message(ctx, "1", "many thanks")
    assert %{"name" => "calm", "props" => %{"by" => "rule_match", "sure" => 0.9, "sense" => "mood"}} = told(ctx, "1")
    refute_received {:asked, _}
    message(ctx, "2", "where is it")
    assert %{"name" => "angry", "props" => %{"by" => "system2", "sure" => 0.8, "decision" => n}} = told(ctx, "2")
    assert is_integer(n)
    assert_received {:asked, [system | _] = asked}
    assert system["content"] =~ "angry: complains" and system["content"] =~ "unknown"
    assert List.last(asked)["content"] =~ "where is it"
  end

  test "what it noticed is something that another rule can want, and can wake another", ctx do
    test = self()
    only = &%{"exact" => %{"type" => &1}}

    other =
      spawn_link(fn ->
        f = fn f ->
          receive do
            {:"$gen_call", from, {:event, event, _, _}} ->
              send(test, {:event, event})
              GenServer.reply(from, {:ok, 1})
              f.(f)
          end
        end

        f.(f)
      end)

    start_supervised!(
      {Board,
       name: ctx.board,
       to: [{ctx.sense, only.("message.new")}, {other, only.("message.angry")}],
       rules: %{"new" => @new, "angry" => @angry}}
    )

    start_supervised!({Sense, ctx.opts})
    message(ctx, "2", "where is it")
    assert_receive {:event, %{"type" => "message.angry", "data" => %{"text" => "2 is angry"}}}, 2_000
    refute_received {:event, _}
    assert %{"system2" => %{"told" => 1}} = record = Sense.record(ctx.path)
    assert map_size(record) == 1
  end

  test "a correction is on the board, in the record, and holds for the same text from then on, also after a restart",
       ctx do
    start(ctx)
    message(ctx, "2", "where is it")
    %{"props" => %{"decision" => seq}} = told(ctx, "2")
    assert_received {:asked, _}
    assert {:error, "it has no label \"glad\""} = Sense.correct(ctx.sense, seq, "glad")
    assert {:error, _} = Sense.correct(ctx.sense, 9_999, "calm")
    assert {:error, _} = Sense.correct(ctx.sense, 1, "calm")
    assert :ok = Sense.correct(ctx.sense, seq, "calm")
    until(fn -> match?([%{"name" => "calm", "props" => %{"by" => "person", "sure" => 1.0}}], sensed(ctx, "2")) end)
    message(ctx, "3", "where is it")
    assert %{"name" => "calm", "props" => %{"by" => "exact_cache"}} = told(ctx, "3")
    :ok = stop_supervised(ctx.sense)
    start_supervised!({Sense, ctx.opts})
    message(ctx, "4", "where is it")
    assert %{"name" => "calm"} = told(ctx, "4")
    refute_received {:asked, _}

    assert %{"system2" => %{"told" => 1, "wrong" => 1, "right" => 0}, "exact_cache" => %{"told" => 2}} =
             Sense.record(ctx.path)
  end

  test "what cannot be told is not on the board, and what was there goes", ctx do
    Agent.update(ctx.says, fn _ -> ~s({"action": "unknown", "confidence": 0.9}) end)
    start(ctx)
    message(ctx, "2", "where is it")
    until(fn -> Sense.record(ctx.path)["nobody"] end)
    assert sensed(ctx, "2") == []

    [%{"m" => [%{"id" => id}]}] = Board.find(ctx.board, [%{"as" => "m", "type" => "Message"}])
    event = &Cascode.Event.new("message.new", "test", %{"text" => &1}, %{"subject" => id})
    {:ok, _} = Session.event(ctx.sense, event.("thanks"))
    assert %{"name" => "calm"} = told(ctx, "2")
    {:ok, _} = Session.event(ctx.sense, event.("hm"))
    until(fn -> sensed(ctx, "2") == [] end)
  end

  test "it waits for a board that is away, writes nothing about what is gone, and marks what strangers wrote", ctx do
    log =
      capture_log(fn ->
        start_supervised!({Sense, ctx.opts})
        event = &Cascode.Event.new("message.new", "test", %{"text" => "thanks"}, %{"subject" => "Message:" <> &1})
        {:ok, _} = Session.event(ctx.sense, event.("gone"))
        {:ok, _} = Session.event(ctx.sense, event.("1"))
        until(fn -> Sense.record(ctx.path)["rule_match"]["told"] == 2 end)
        start_supervised!({Board, name: ctx.board, rules: %{}})
        message(ctx, "1", "thanks")
        assert %{"name" => "calm"} = node = told(ctx, "1")
        refute node["untrusted"]

        assert [%{"key" => "1"}] =
                 Board.around(ctx.board, ["Message:1", "Message:gone", "Sensed:mood:Message:gone"], 0)["nodes"]
      end)

    assert log =~ "its board is away"
    :ok = Board.rules(ctx.board, %{"new" => @new})

    :ok =
      Board.add(ctx.board, %{
        "nodes" => [%{"type" => "Message", "key" => "5", "props" => %{"text" => "thanks"}}],
        "untrusted" => true
      })

    {:ok, _} =
      Session.event(
        ctx.sense,
        Cascode.Event.new("message.new", "test", %{"text" => "thanks"}, %{"subject" => "Message:5", "untrusted" => true})
      )

    assert %{"untrusted" => true} = told(ctx, "5")
  end

  test "what is not a sense is refused at the start", ctx do
    for {bad, why} <- [
          {[labels: ["angry"]], "two `:labels`"},
          {[labels: ["angry", "unknown"]], "unknown"},
          {[sense: "Mood!"], "a name"},
          {[board: nil], ":board"},
          {[labels: ["angry", "glad"]], "none of its labels"}
        ] do
      assert_raise ArgumentError, ~r/#{why}/, fn -> Sense.start_link(Keyword.merge(ctx.opts, bad)) end
    end
  end
end
