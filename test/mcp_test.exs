defmodule Cascode.MCPTest do
  # tools of an MCP server in System 2's catalog, against a scripted server and a scripted model on 127.0.0.1
  use ExUnit.Case, async: true

  alias Cascode.{HTTP, JSON, Ledger, StubGateway}
  alias Cascode.System2.{Loop, MCP}
  alias Cascode.Tier.System2

  # serves one answer to each request: `answer.(request's id)` is a status and a body
  defp server(answer) do
    test = self()

    {_, port} =
      HTTP.serve(fn request, socket ->
        body = JSON.decode!(request.body)
        send(test, {:asked, request.headers, body})
        {status, reply} = answer.(body["id"])
        HTTP.respond(socket, status, [], reply)
      end)

    [url: "http://127.0.0.1:#{port}/mcp"]
  end

  defp tool(server, own \\ []) do
    parameters = %{"type" => "object", "properties" => %{"query" => %{"type" => "string"}}, "required" => ["query"]}

    base = [
      name: "web_search",
      as: "vendor_search",
      description: "Search the web.",
      parameters: parameters,
      example: %{"query" => "x"},
      for: [:private],
      sends: true
    ]

    MCP.tool(server, Keyword.merge(base, own))
  end

  defp reply(id, result), do: JSON.encode!(%{"jsonrpc" => "2.0", "id" => id, "result" => result})
  defp said(text), do: %{"resultType" => "complete", "content" => [%{"type" => "text", "text" => text}]}

  test "a call is one request in the current revision, with the arguments that are always sent" do
    tool = tool(server(fn id -> {200, reply(id, said("found"))} end), always: %{"detail" => "compact"})
    assert tool.run.(%{"query" => "q", "detail" => "full"}) == {:ok, "found"}

    assert_received {:asked, headers, %{"method" => "tools/call", "params" => params}}
    assert %{"name" => "vendor_search", "arguments" => %{"query" => "q", "detail" => "compact"}} = params
    assert params["_meta"]["io.modelcontextprotocol/protocolVersion"] == "2026-07-28"

    assert %{
             "mcp-protocol-version" => "2026-07-28",
             "mcp-method" => "tools/call",
             "mcp-name" => "vendor_search",
             "accept" => "application/json, text/event-stream"
           } = headers
  end

  test "an answer may come as a stream, after notifications" do
    note = JSON.encode!(%{"jsonrpc" => "2.0", "method" => "notifications/progress", "params" => %{}})

    stream = fn id ->
      {200, ": hi\r\n\r\nevent: message\ndata: #{note}\n\nid: 1\ndata: #{reply(id, said("late"))}\n\n"}
    end

    assert tool(server(stream)).run.(%{}) == {:ok, "late"}
  end

  test "what is not an answer is an error the model can read" do
    error = fn id ->
      JSON.encode!(%{"jsonrpc" => "2.0", "id" => id, "error" => %{"code" => -32_022, "message" => "old"}})
    end

    failed = Map.put(said("no such page"), "isError", true)
    image = %{"content" => [%{"type" => "image", "data" => "AAAA"}, %{"type" => "text", "text" => "t"}]}
    asks = %{"resultType" => "input_required", "inputRequests" => %{}}
    run = fn answer -> tool(server(answer)).run.(%{}) end

    assert run.(&{200, reply(&1, failed)}) == {:error, "no such page"}
    assert run.(&{400, error.(&1)}) == {:error, "The tool's server refused: old"}
    assert run.(fn _ -> {400, error.(nil)} end) == {:error, "The tool's server refused: old"}
    assert run.(&{200, reply(&1, image)}) == {:ok, "[image left out]\nt"}
    assert {:error, "The tool asks for input" <> _} = run.(&{200, reply(&1, asks)})
    assert {:error, "The tool's server answered 502" <> _} = run.(fn _ -> {502, "bad gateway"} end)
    # an answer to another request is not this one's
    assert {:error, "The tool's server answered 200" <> _} = run.(&{200, reply(&1 + 1, said("other"))})
    assert {:error, "The tool's server did not answer" <> _} = tool(url: "http://127.0.0.1:1/mcp").run.(%{})
  end

  ## In a run

  defp options(gateway, own) do
    base = [gateway: gateway, model: "m", local: ["m"], backend: {Loop, []}]
    Keyword.merge(base, own)
  end

  test "a tool named for a run is advertised by itself, and its call is a step" do
    path = Path.join(System.tmp_dir!(), "mcp-#{System.unique_integer([:positive])}.jsonl")
    on_exit(fn -> File.rm(path) end)
    search = tool(server(fn id -> {200, reply(id, said("a page"))} end))
    {gateway, requests} = StubGateway.start([{"cascode_web_search", %{"query" => "otp"}}, "Done."], Loop)

    tier = {System2, options(gateway, catalog: [search], tools: ["web_search", "file_gap"])}
    {:ok, loop} = Cascode.new(ledger_path: path, tiers: [tier])
    {_, loop} = Cascode.decide(loop, %{"text" => "find otp"})
    Cascode.close(loop)

    assert ["file_gap", "web_search"] = for(t <- hd(requests.())["tools"], do: t["function"]["name"]) |> Enum.sort()
    steps = for %{"entry" => %{"step" => "tool"} = e} <- Ledger.read(path), do: e
    assert [%{"tool" => "web_search", "arguments" => %{"query" => "otp"}, "ok" => true, "result" => "a page"}] = steps
  end

  describe "a tool that sends outside, in a private run, is alone with the task" do
    setup do
      %{search: tool(url: "http://127.0.0.1:1/mcp")}
    end

    defp init(own), do: System2.init(options("http://127.0.0.1:1/v1", own), [])

    defp refused(own, names) do
      error = assert_raise ArgumentError, fn -> init(own) end
      assert error.message =~ "may not have #{names}"
    end

    test "with the run's own tools", %{search: search} do
      assert {:ok, _} = init(catalog: [search], tools: ["web_search", "file_gap"])
      refused([catalog: [search], tools: ["web_search", "ledger"]], "ledger")
      refused([catalog: [search], tools: ["web_search", "read"], workspace: "."], "read")
      refused([catalog: [search], tools: ["web_search"], remind: fn _ -> {:ok, ""} end], "remind")
      # named or found, it is the same tool
      refused([catalog: [search]], "ledger, find_tools, use_tool")
      # another tool of the catalog may bring something private
      files = Map.merge(search, %{name: "files", sends: false})
      refused([catalog: [search, files], tools: ["web_search", "files"]], "files")
    end

    test "with a recipe's tools, and in a delegate", %{search: search} do
      table = fn tools ->
        %{"local" => ["m"], "classes" => %{"c" => %{"tools" => tools, "models" => %{"local only" => "m"}}}}
      end

      own = [model: nil, catalog: [search], recall: fn _ -> {:ok, ""} end]
      assert {:ok, _} = init([recipes: table.(["web_search"])] ++ own)
      refused([recipes: table.(["web_search", "recall"])] ++ own, "recall")
      assert {:ok, _} = init(delegates: %{"w" => [catalog: [search], tools: ["web_search"]]})
      refused([delegates: %{"w" => [catalog: [search], tools: ["web_search", "ledger"]]}], "ledger")
    end

    test "and one that is only for open tasks is not held to this", %{search: search} do
      assert {:ok, _} = init(catalog: [%{search | for: [:open]}], tools: ["web_search", "ledger"])
    end
  end
end
