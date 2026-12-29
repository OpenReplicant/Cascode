defmodule Cascode.TraceTest do
  use ExUnit.Case, async: true
  import ExUnit.CaptureLog
  alias Cascode.{HTTP, JSON, Session, Trace}

  @moduletag :tmp_dir
  @parent "00-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-01"

  # takes traces, and answers as a model; `status` is what traces are answered with
  setup ctx do
    test = self()
    status = start_supervised!({Agent, fn -> 200 end})

    {_, port} =
      HTTP.serve(fn request, socket ->
        case request.path do
          "/v1/traces" ->
            now = Agent.get(status, & &1)
            send(test, {:traces, now, JSON.decode!(request.body)})
            HTTP.respond(socket, now, [], "{}")

          _ ->
            body = JSON.decode!(request.body)
            send(test, {:model, request.headers["traceparent"], self()})
            said = if length(body["messages"]) > 2, do: %{"content" => "secret answer"}, else: tool_call()

            answer = %{
              "choices" => [%{"message" => Map.put(said, "role", "assistant"), "finish_reason" => "stop"}],
              "usage" => %{"prompt_tokens" => 12, "completion_tokens" => 3}
            }

            HTTP.respond(socket, 200, [{"content-type", "application/json"}], JSON.encode!(answer))
        end
      end)

    name = :"trace_#{System.unique_integer([:positive])}"
    start_supervised!({Trace, name: name, url: "http://127.0.0.1:#{port}", every: 20, retry_most: 50})
    File.write!(Path.join(ctx.tmp_dir, "a.txt"), "secret file")

    system2 =
      {Cascode.Tier.System2,
       gateway: "http://127.0.0.1:#{port}/v1", model: "small", local: ["small"], tools: ["read"], workspace: ctx.tmp_dir}

    loop = [
      ledger_path: Path.join(ctx.tmp_dir, "ledger.jsonl"),
      tiers: [{Cascode.Tier.RuleMatch, []}, system2],
      hooks: [{:trace, name}]
    ]

    %{name: name, loop: loop, status: status}
  end

  defp tool_call do
    call = %{"name" => "read", "arguments" => JSON.encode!(%{"path" => "a.txt"})}
    %{"content" => nil, "tool_calls" => [%{"id" => "1", "type" => "function", "function" => call}]}
  end

  # all spans until `decide` is among them, by name
  defp spans(seen \\ []) do
    assert_receive {:traces, 200, %{"resourceSpans" => [%{"scopeSpans" => [%{"spans" => new}]}]} = sent}, 5_000
    refute inspect(sent) =~ "secret"
    seen = seen ++ new
    if Enum.any?(seen, &(&1["name"] == "decide")), do: seen, else: spans(seen)
  end

  defp about(span, key), do: Enum.find_value(span["attributes"], &(&1["key"] == key && &1["value"]))

  test "a decision is one tree of spans, without what was said in it, and the model's gateway is told of it", ctx do
    {:ok, loop} = Cascode.new(ctx.loop)

    {%{"tier" => "system2", "seq" => seq}, loop} =
      Cascode.decide(loop, %{"text" => "secret question"}, trace: Trace.from(%{"traceparent" => @parent}))

    Cascode.close(loop)
    spans = spans()

    assert Enum.map(spans, & &1["name"]) ==
             [
               "tier rule_match",
               "chat small",
               "execute_tool read",
               "chat small",
               "invoke_agent",
               "tier system2",
               "decide"
             ]

    assert spans |> Enum.map(& &1["traceId"]) |> Enum.uniq() == ["4bf92f3577b34da6a3ce929d0e0e4736"]
    by = Map.new(spans, &{&1["name"], &1})
    up = fn name -> Enum.find_value(spans, &(&1["spanId"] == by[name]["parentSpanId"] && &1["name"])) end
    assert by["decide"]["parentSpanId"] == "00f067aa0ba902b7"

    assert Enum.map(["tier rule_match", "tier system2", "invoke_agent", "chat small", "execute_tool read"], up) ==
             ["decide", "decide", "tier system2", "invoke_agent", "invoke_agent"]

    assert about(by["decide"], "cascode.decision") == %{"intValue" => "#{seq}"}
    assert about(by["chat small"], "gen_ai.usage.input_tokens") == %{"intValue" => "12"}
    assert %{"doubleValue" => first} = about(by["chat small"], "cascode.first_ms")
    assert first > 0
    assert by["chat small"]["kind"] == 3
    for s <- spans, do: assert(String.to_integer(s["endTimeUnixNano"]) >= String.to_integer(s["startTimeUnixNano"]))

    chats = for %{"name" => "chat small"} = s <- spans, do: "00-#{s["traceId"]}-#{s["spanId"]}-01"
    assert_received {:model, one, _}
    assert_received {:model, two, _}
    assert [one, two] == chats
  end

  test "an event's trace goes on through a session", ctx do
    session = start_supervised!({Session, loop: ctx.loop})

    {:ok, _} =
      Session.event(session, %{
        "specversion" => "1.0",
        "id" => "1",
        "type" => "t",
        "source" => "s",
        "traceparent" => @parent,
        "data" => %{"text" => "x"}
      })

    assert %{"parentSpanId" => "00f067aa0ba902b7"} = Enum.find(spans(), &(&1["name"] == "decide"))
  end

  test "without a trace nothing is told to the gateway", ctx do
    {:ok, loop} = Cascode.new(Keyword.delete(ctx.loop, :hooks))
    {_, loop} = Cascode.decide(loop, %{"text" => "x"})
    Cascode.close(loop)
    assert_received {:model, nil, _}
    refute_receive {:traces, _, _}, 50
  end

  test "one that is not taken is sent again, one that is refused is dropped, and the oldest go when there is no room",
       ctx do
    log =
      capture_log(fn ->
        Agent.update(ctx.status, fn _ -> 503 end)
        [{:trace, ctx.name}] |> Trace.open("one") |> Trace.close()
        assert_receive {:traces, 503, _}, 1_000
        assert_receive {:traces, 503, _}, 1_000
        Agent.update(ctx.status, fn _ -> 200 end)
        assert_receive {:traces, 200, _}, 1_000
        Agent.update(ctx.status, fn _ -> 400 end)
        [{:trace, ctx.name}] |> Trace.open("two") |> Trace.close(%{}, "timeout")
        assert_receive {:traces, 400, _}, 1_000
        refute_receive {:traces, _, _}, 100
      end)

    assert length(String.split(log, "sent again")) == 2
    assert log =~ "refused (400)"

    small = start_supervised!({Trace, url: "http://127.0.0.1:1", most: 3}, id: :small)
    for n <- 1..9, do: [{:trace, small}] |> Trace.open("s#{n}") |> Trace.close()
    assert %{n: 3} = :sys.get_state(small)
  end

  test "a trace process that is not there changes nothing", ctx do
    {:ok, loop} = Cascode.new(Keyword.put(ctx.loop, :hooks, [{:trace, :nobody_here}]))
    assert {%{"action" => "reply"}, loop} = Cascode.decide(loop, %{"text" => "hi"})
    Cascode.close(loop)
  end

  test "what is not a traceparent begins a trace of its own" do
    for bad <- [nil, "x", String.replace(@parent, "4", "g"), "00-#{String.duplicate("0", 32)}-00f067aa0ba902b7-01"] do
      assert {<<_::binary-size(32)>>, nil} = Trace.from(%{"traceparent" => bad})
    end
  end
end
