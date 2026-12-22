# A scripted ACP agent, for the offline tests: it answers a prompt the way a real one does, by asking the model at
# STUB_URL and calling the tools the model asks for, until the model stops. STUB_MODE makes it misbehave.
defmodule StubAgent do
  alias Cascode.{HTTP, JSON}

  def main do
    # at once, not after the second an orderly stop takes
    {:ok, _} = System.trap_signal(:sigterm, fn -> System.halt(0) end)
    if mode() == "noise", do: IO.puts("not a message")
    loop(%{})
  end

  defp mode, do: System.get_env("STUB_MODE")

  defp loop(state) do
    case IO.read(:stdio, :line) do
      line when is_binary(line) -> line |> JSON.decode!() |> handle(state) |> loop()
      _ -> :ok
    end
  end

  defp handle(%{"method" => "initialize", "id" => id}, state) do
    version = if mode() == "future", do: 2, else: 1
    result(id, %{"protocolVersion" => version, "agentCapabilities" => %{"mcpCapabilities" => %{"http" => true}}})
    state
  end

  defp handle(
         %{"method" => "session/new", "id" => id, "params" => %{"cwd" => cwd, "mcpServers" => [mcp]} = params},
         state
       ) do
    # an empty folder, as the run promises
    [] = File.ls!(cwd)
    result(id, %{"sessionId" => "s1"})
    state = Map.put(state, :meta, params["_meta"])
    Map.merge(state, %{url: mcp["url"], headers: for(h <- mcp["headers"], do: {h["name"], h["value"]})})
  end

  defp handle(%{"method" => "session/prompt", "id" => id, "params" => %{"prompt" => [%{"text" => text}]}}, state) do
    case mode() do
      "hang" -> Process.sleep(:infinity)
      "exit" -> System.halt(3)
      "permission" -> ask_permission()
      "limit" -> limit(id)
      _ -> :ok
    end

    %{"tools" => tools} = mcp(state, "tools/list", %{})

    tools =
      for t <- tools do
        f = %{"name" => "cascode_" <> t["name"], "description" => t["description"], "parameters" => t["inputSchema"]}
        %{"type" => "function", "function" => f}
      end

    system = %{"role" => "system", "content" => "the backend's own prompt"}
    stop = turn([system, %{"role" => "user", "content" => text}], tools, state, 1)

    # as an agent with a model of its own reports what it used, once, with what it was told when its session was opened
    if state.meta do
      update(%{"sessionUpdate" => "usage_update", "used" => 1, "cost" => %{"amount" => 0.25, "currency" => "USD"}})
      usage = %{"inputTokens" => state.meta["steps"], "cachedReadTokens" => 1000, "outputTokens" => 7}
      result(id, %{"stopReason" => stop, "usage" => usage})
    else
      result(id, %{"stopReason" => stop})
    end

    state
  end

  defp handle(_, state), do: state

  # as Claude Code at its cap on turns: what it cost, then an error in place of an answer
  defp limit(id) do
    update(%{"sessionUpdate" => "usage_update", "used" => 4000, "cost" => %{"amount" => 0.5, "currency" => "USD"}})
    say(%{"id" => id, "error" => %{"code" => -32603, "message" => "too many turns"}})
    Process.sleep(:infinity)
  end

  defp ask_permission do
    options = [%{"optionId" => "yes", "kind" => "allow_once"}, %{"optionId" => "no", "kind" => "reject_once"}]
    params = %{"sessionId" => "s1", "toolCall" => %{"title" => "bash"}, "options" => options}
    say(%{"id" => 900, "method" => "session/request_permission", "params" => params})
    %{"id" => 900, "result" => %{"outcome" => %{"optionId" => "no"}}} = JSON.decode!(IO.read(:stdio, :line))
  end

  defp turn(messages, tools, state, n) do
    body = %{"model" => "system2", "stream" => true, "max_tokens" => 4096, "messages" => messages, "tools" => tools}
    headers = [{"authorization", "Bearer " <> System.fetch_env!("STUB_TOKEN")}]

    url = System.fetch_env!("STUB_URL") <> "/chat/completions"
    {:ok, {200, sse}} = HTTP.request("POST", url, headers, JSON.encode!(body), nil, &read(&1, &2, state))
    reply = Cascode.System2.Reply.parse(sse)
    if reply["text"] != "", do: update(%{"sessionUpdate" => "agent_message_chunk", "content" => text(reply["text"])})

    if reply["tool_calls"] == [] do
      "end_turn"
    else
      calls = for {c, i} <- Enum.with_index(reply["tool_calls"]), do: Map.put(c, "id", "call#{n}_#{i}")
      known = for t <- tools, do: t["function"]["name"]

      said = %{
        "role" => "assistant",
        "content" => reply["text"],
        "reasoning_content" => reply["reasoning"],
        "tool_calls" => for(c <- calls, do: %{"id" => c["id"], "type" => "function", "function" => Map.delete(c, "id")})
      }

      results =
        for c <- calls, do: %{"role" => "tool", "tool_call_id" => c["id"], "content" => use_tool(c, known, state)}

      turn(messages ++ [said | results], tools, state, n + 1)
    end
  end

  defp read({:head, status, _}, _, _state), do: {status, ""}

  defp read({:data, data}, {status, sse}, state) do
    sse = sse <> data

    # as a real backend does: the tool is called once its arguments are whole, with the reply still open
    with "eager" <- mode(),
         nil <- Process.get(:called),
         %{"tool_calls" => [%{"name" => "cascode_" <> name, "arguments" => args}]} <- Cascode.System2.Reply.parse(sse),
         {:ok, %{} = args} <- JSON.decode(args) do
      Process.put(:called, mcp(state, "tools/call", %{"name" => name, "arguments" => args}))
    end

    {status, sse}
  end

  defp use_tool(call, known, state) do
    update(%{
      "sessionUpdate" => "tool_call",
      "toolCallId" => call["id"],
      "title" => call["name"],
      "status" => "pending"
    })

    {status, text} =
      if call["name"] in known do
        params = %{
          "name" => String.replace_prefix(call["name"], "cascode_", ""),
          "arguments" => JSON.decode!(call["arguments"])
        }

        %{"content" => [%{"text" => text}]} = Process.get(:called) || mcp(state, "tools/call", params)
        {"completed", text}
      else
        {"failed", "unavailable tool 'invalid'"}
      end

    update(%{"sessionUpdate" => "tool_call_update", "toolCallId" => call["id"], "status" => status})
    text
  end

  defp mcp(state, method, params) do
    body = JSON.encode!(%{"jsonrpc" => "2.0", "id" => 1, "method" => method, "params" => params})
    {:ok, 200, answer} = HTTP.fetch("POST", state.url, state.headers, body)
    JSON.decode!(answer)["result"]
  end

  defp text(text), do: %{"type" => "text", "text" => text}
  defp update(update), do: say(%{"method" => "session/update", "params" => %{"sessionId" => "s1", "update" => update}})
  defp result(id, result), do: say(%{"id" => id, "result" => result})
  defp say(message), do: IO.puts(JSON.encode!(Map.put(message, "jsonrpc", "2.0")))
end

StubAgent.main()
