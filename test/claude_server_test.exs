defmodule Cascode.ClaudeServerTest do
  # it changes the environment of this program
  use ExUnit.Case, async: false
  import ExUnit.CaptureLog
  alias Cascode.{ClaudeServer, HTTP, JSON}

  @moduletag :tmp_dir
  @moduletag :capture_log
  @key "a-key-of-the-tests-only"
  @token "sk-ant-oat01-not-a-real-one"
  @tools [
    %{
      "type" => "function",
      "function" => %{
        "name" => "read",
        "description" => "Reads a file.",
        "parameters" => %{"type" => "object", "properties" => %{"path" => %{"type" => "string"}}}
      }
    },
    %{"type" => "function", "function" => %{"name" => "now"}}
  ]

  setup %{tmp_dir: tmp} do
    given = %{
      "CLAUDE_CODE_OAUTH_TOKEN" => @token,
      "ANTHROPIC_API_KEY" => "sk-ant-api-other",
      "ANTHROPIC_BASE_URL" => "http://127.0.0.1:9",
      "SOME_SECRET" => "swordfish",
      "TMPDIR" => Path.join(tmp, "tmp")
    }

    before = Map.new(given, fn {name, _} -> {name, System.get_env(name)} end)
    System.put_env(given)
    on_exit(fn -> System.put_env(before) end)
    File.mkdir!(Path.join(tmp, "tmp"))
    program = Path.join(tmp, "claude")
    File.cp!("test/support/fake_claude.sh", program)
    {:ok, program: program}
  end

  defp server(ctx, opts \\ []) do
    pid = start_supervised!({ClaudeServer, [key: @key, port: 0, program: ctx.program] ++ opts})
    "http://127.0.0.1:#{ClaudeServer.port(pid)}"
  end

  defp post(url, request, key \\ @key) do
    headers = [{"authorization", "Bearer " <> key}, {"content-type", "application/json"}]
    body = if is_binary(request), do: request, else: JSON.encode!(request)

    keep = fn
      {:head, status, headers}, _ -> {status, headers, ""}
      {:data, data}, {status, headers, got} -> {status, headers, got <> data}
    end

    {:ok, answer} = HTTP.request("POST", url <> "/v1/chat/completions", headers, body, nil, keep, 20_000)
    answer
  end

  defp ask(text, more \\ %{}),
    do: Map.merge(%{"model" => "claude-haiku-5-5", "messages" => [%{"role" => "user", "content" => text}]}, more)

  defp whole(url, request) do
    {200, _, body} = post(url, request)
    JSON.decode!(body)
  end

  defp events(body), do: for("data: " <> data <- String.split(body, "\n"), data != "[DONE]", do: JSON.decode!(data))
  defp given(ctx, name), do: ctx.tmp_dir |> Path.join(name) |> File.read!()
  defp lines(ctx), do: ctx |> given("stdin") |> String.split("\n", trim: true) |> Enum.map(&JSON.decode!/1)

  defp until(check, left \\ 60) do
    cond do
      check.() -> true
      left == 0 -> false
      true -> Process.sleep(50) && until(check, left - 1)
    end
  end

  defp alive?(ctx, name) do
    pid = ctx |> given(name) |> String.trim()
    match?({_, 0}, System.cmd("kill", ["-0", pid], stderr_to_stdout: true))
  end

  defp folders(ctx), do: ctx.tmp_dir |> Path.join("tmp/cascode-claude-*") |> Path.wildcard()

  test "nothing starts without a proper key, a program and names of models", ctx do
    Process.flag(:trap_exit, true)
    start = &ClaudeServer.start_link(Keyword.merge([key: @key, port: 0, program: ctx.program], &1))
    assert_raise ArgumentError, ~r/:key/, fn -> start.(key: nil) end
    assert_raise ArgumentError, ~r/:key/, fn -> start.(key: "short") end
    assert_raise ArgumentError, ~r/no such program/, fn -> start.(program: "no-such-claude") end
    assert_raise ArgumentError, ~r/names of models/, fn -> start.(models: ["--dangerously-skip-permissions"]) end
    assert_raise ArgumentError, ~r/effort/, fn -> start.(effort: "--x") end
    assert_raise ArgumentError, ~r/:runs/, fn -> start.(runs: 0) end
  end

  test "the environment's settings" do
    names = ~w(KEY IP PORT MODELS RUNS SECONDS EFFORT PROGRAM)
    before = Map.new(names, &{"CLAUDE_SERVER_" <> &1, System.get_env("CLAUDE_SERVER_" <> &1)})
    on_exit(fn -> System.put_env(before) end)
    System.put_env(Map.new(before, fn {name, _} -> {name, nil} end))
    assert_raise ArgumentError, ~r/CLAUDE_SERVER_KEY/, &ClaudeServer.from_env/0
    System.put_env(%{"CLAUDE_SERVER_KEY" => @key, "CLAUDE_SERVER_PORT" => ""})
    assert [key: key] = ClaudeServer.from_env()
    assert key.() == @key
    set = %{"CLAUDE_SERVER_IP" => "0.0.0.0", "CLAUDE_SERVER_PORT" => "9000", "CLAUDE_SERVER_MODELS" => "a, b"}
    System.put_env(set)
    assert [_, ip: {0, 0, 0, 0}, port: 9000, models: ["a", "b"]] = ClaudeServer.from_env()
    System.put_env("CLAUDE_SERVER_RUNS", "many")
    assert_raise ArgumentError, ~r/CLAUDE_SERVER_RUNS/, &ClaudeServer.from_env/0
  end

  test "every caller needs the key, but for /health", ctx do
    url = server(ctx, models: ["a", "b"])
    assert {:ok, 200, _} = HTTP.fetch("GET", url <> "/health", [], "")
    assert {:ok, 401, _} = HTTP.fetch("GET", url <> "/v1/models", [], "")
    assert {401, _, _} = post(url, ask("Hi"), "another-key-altogether")
    refute File.exists?(Path.join(ctx.tmp_dir, "args"))
    {:ok, 200, body} = HTTP.fetch("GET", url <> "/v1/models", [{"authorization", "Bearer " <> @key}], "")
    assert %{"object" => "list", "data" => [%{"id" => "a", "object" => "model"}, %{"id" => "b"}]} = JSON.decode!(body)
    assert {404, _, body} = post(url, ask("Hi"))
    assert %{"error" => %{"code" => "model_not_found"}} = JSON.decode!(body)
  end

  test "a whole answer, with its usage as OpenAI counts it", ctx do
    answer = whole(server(ctx), ask("Hi"))
    assert %{"object" => "chat.completion", "model" => "claude-haiku-5-5", "choices" => [choice]} = answer
    assert %{"finish_reason" => "stop", "message" => %{"role" => "assistant", "content" => "Hello, you."}} = choice

    assert %{
             "prompt_tokens" => 432,
             "completion_tokens" => 9,
             "total_tokens" => 441,
             "prompt_tokens_details" => %{"cached_tokens" => 400},
             "completion_tokens_details" => %{"reasoning_tokens" => 4}
           } = answer["usage"]
  end

  test "a streamed answer; its usage only when it is asked for", ctx do
    url = server(ctx)
    {200, headers, body} = post(url, ask("Hi", %{"stream" => true, "stream_options" => %{"include_usage" => true}}))
    assert headers["content-type"] == "text/event-stream"
    assert String.ends_with?(body, "data: [DONE]\n\n")
    assert [one, two, last, usage] = events(body)
    assert %{"choices" => [%{"delta" => %{"role" => "assistant", "content" => "Hello, "}}]} = one
    assert [%{"delta" => two, "finish_reason" => nil}] = two["choices"]
    assert two == %{"content" => "you."}
    assert [%{"delta" => %{}, "finish_reason" => "stop"}] = last["choices"]
    assert %{"choices" => [], "usage" => %{"prompt_tokens" => 432}} = usage
    assert one["id"] == usage["id"]

    {200, _, body} = post(url, ask("Hi", %{"stream" => true}))
    assert length(events(body)) == 3
  end

  test "claude starts with the caller's system prompt and nothing of the person's, in an empty folder", ctx do
    messages = [
      %{"role" => "system", "content" => "One."},
      %{"role" => "developer", "content" => [%{"type" => "text", "text" => "Two."}]},
      %{"role" => "user", "content" => "Hi"}
    ]

    whole(server(ctx, effort: "low"), ask("", %{"messages" => messages, "max_tokens" => 77}))
    args = ctx |> given("args") |> String.split("\n")
    pairs = Enum.zip(args, tl(args))
    assert given(ctx, "system") == "One.\n\nTwo."
    assert given(ctx, "folder") == ""

    for pair <- [{"--tools", ""}, {"--setting-sources", ""}, {"--effort", "low"}, {"--model", "claude-haiku-5-5"}],
        do: assert(pair in pairs)

    for flag <- ~w(-p --strict-mcp-config --no-session-persistence --disable-slash-commands), do: assert(flag in args)
    refute "--mcp-config" in args

    env = ctx |> given("env") |> String.split("\n")
    assert ("CLAUDE_CODE_OAUTH_TOKEN=" <> @token) in env
    assert "CLAUDE_CODE_MAX_OUTPUT_TOKENS=77" in env
    assert "CLAUDE_CODE_DISABLE_CLAUDE_MDS=1" in env
    refute Enum.any?(env, &(&1 =~ ~r/^(ANTHROPIC_|SOME_SECRET|CLAUDE_SERVER_|MIX_)/))

    assert until(fn -> folders(ctx) == [] end)
  end

  test "earlier turns are given as they were, each after the one before it is taken", ctx do
    calls =
      for {id, args} <- [{"c", ~s({"path":"a"})}, {"d", ""}],
          do: %{"id" => id, "type" => "function", "function" => %{"name" => "read", "arguments" => args}}

    messages = [
      %{"role" => "user", "content" => "u1"},
      %{"role" => "assistant", "content" => nil, "tool_calls" => calls},
      %{"role" => "tool", "tool_call_id" => "d", "content" => "of d"},
      %{"role" => "tool", "tool_call_id" => "c", "content" => "of c"},
      %{"role" => "assistant", "content" => "a2"},
      %{
        "role" => "user",
        "content" => [
          %{"type" => "text", "text" => "u3"},
          %{"type" => "image_url", "image_url" => %{"url" => "data:image/png;base64,AAAA"}}
        ]
      }
    ]

    whole(server(ctx), ask("", %{"messages" => messages}))
    refute File.exists?(Path.join(ctx.tmp_dir, "early"))
    assert [u1, a1, results, a2, u3] = lines(ctx)
    assert %{"shouldQuery" => false, "client_composed" => true, "message" => %{"content" => [%{"text" => "u1"}]}} = u1
    assert [%{"type" => "tool_use", "id" => c, "input" => %{"path" => "a"}}, %{"id" => d}] = a1["message"]["content"]
    assert hd(a1["message"]["content"])["name"] == "mcp__t__read"
    assert c != d

    assert [
             %{"type" => "tool_result", "tool_use_id" => ^d, "content" => [%{"text" => "of d"}]},
             %{"tool_use_id" => ^c, "content" => [%{"text" => "of c"}]}
           ] = results["message"]["content"]

    assert %{"type" => "assistant", "message" => %{"content" => [%{"text" => "a2"}]}} = a2
    refute Map.has_key?(u3, "shouldQuery")
    assert [%{"text" => "u3"}, %{"type" => "image", "source" => %{"data" => "AAAA"}}] = u3["message"]["content"]
  end

  test "what cannot be done is refused in words, and no claude starts", ctx do
    url = server(ctx)
    call = %{"id" => "c", "type" => "function", "function" => %{"name" => "read", "arguments" => "{}"}}
    user = %{"role" => "user", "content" => "Hi"}
    turns = &ask("", %{"messages" => &1})

    for {request, words} <- [
          {"{", "JSON object"},
          {ask("Hi", %{"n" => 2}), "`n`"},
          {ask("Hi", %{"stop" => ["x"]}), "`stop`"},
          {ask("Hi", %{"max_tokens" => "9"}), "`max_tokens`"},
          {ask("Hi", %{"reasoning_effort" => "--x"}), "`reasoning_effort`"},
          {ask("Hi", %{"response_format" => %{"type" => "json_schema"}}), "`response_format`"},
          {ask("Hi", %{"tools" => [%{"type" => "function", "function" => %{"name" => "a b"}}]}), "name"},
          {ask("Hi", %{"tools" => [%{"type" => "function", "function" => []}]}), "tools"},
          {ask("", %{"messages" => [%{"role" => "user", "content" => %{}}]}), "content"},
          {turns.([]), "last message"},
          {turns.([user, %{"role" => "assistant", "content" => "So"}]), "last message"},
          {turns.([user, %{"role" => "assistant", "tool_calls" => [call]}, user]), "no message with its result"},
          {turns.([user, %{"role" => "tool", "tool_call_id" => "c", "content" => "x"}]), "answers no call"},
          {turns.([%{"role" => "user", "content" => [%{"type" => "input_audio"}]}]), "part of a message"}
        ] do
      assert {400, _, body} = post(url, request)
      assert %{"error" => %{"type" => "invalid_request_error", "message" => message}} = JSON.decode!(body)
      assert message =~ words
    end

    refute File.exists?(Path.join(ctx.tmp_dir, "args"))
  end

  test "a prompt becomes neither a flag nor a word of a shell", ctx do
    made = Path.join(ctx.tmp_dir, "made")
    text = "--dangerously-skip-permissions\n$(touch #{made}); `touch #{made}` '\" @/etc/hostname"
    schema = %{"type" => "object", "description" => text}
    format = %{"type" => "json_schema", "json_schema" => %{"schema" => schema}}
    messages = [%{"role" => "system", "content" => text}, %{"role" => "user", "content" => text <> "STRUCTURED"}]
    whole(server(ctx), ask("", %{"messages" => messages, "response_format" => format}))
    refute File.exists?(made)
    assert given(ctx, "system") == text
    args = ctx |> given("args") |> String.split("\n")
    refute "--dangerously-skip-permissions" in args
    # the schema is one argument, as it was sent
    assert args |> Enum.drop_while(&(&1 != "--json-schema")) |> Enum.at(1) |> JSON.decode!() == schema
    assert [%{"message" => %{"content" => [%{"text" => got}]}, "client_composed" => true}] = lines(ctx)
    assert got == text <> "STRUCTURED"
  end

  test "an answer by a JSON schema is its JSON, and nothing said beside it", ctx do
    url = server(ctx)
    format = %{"type" => "json_schema", "json_schema" => %{"name" => "x", "schema" => %{"type" => "object"}}}
    answer = whole(url, ask("STRUCTURED", %{"response_format" => format}))

    assert [%{"message" => %{"content" => ~s({"city":"Rome"})} = message, "finish_reason" => "stop"}] =
             answer["choices"]

    refute Map.has_key?(message, "tool_calls")

    assert {502, _, body} = post(url, ask("UNFIT", %{"response_format" => format}))
    assert body =~ "fits the JSON schema"
  end

  test "tools: claude is told of them, their calls go back, and none runs here", ctx do
    url = server(ctx)
    answer = whole(url, ask("CALLS", %{"tools" => @tools}))
    assert [%{"finish_reason" => "tool_calls", "message" => message}] = answer["choices"]
    assert message["content"] == "Looking."

    assert [
             %{"id" => "toolu_a1", "type" => "function", "function" => %{"name" => "read", "arguments" => first}},
             %{"id" => "toolu_a2", "function" => %{"name" => "now", "arguments" => "{}"}}
           ] = message["tool_calls"]

    assert JSON.decode!(first) == %{"path" => "a.txt"}
    assert answer["usage"]["completion_tokens"] == 9

    {200, _, body} = post(url, ask("CALLS", %{"tools" => @tools, "stream" => true}))
    deltas = for %{"choices" => [%{"delta" => %{"tool_calls" => [call]}}]} <- events(body), do: call
    assert [%{"index" => 0, "id" => "toolu_a1", "function" => %{"name" => "read"}} | _] = deltas
    joined = for %{"index" => 0, "function" => f} <- deltas, into: "", do: f["arguments"]
    assert joined == first
    assert %{"choices" => [%{"finish_reason" => "tool_calls"}]} = List.last(events(body))

    answer = whole(url, ask("CALLS", %{"tools" => @tools, "parallel_tool_calls" => false}))
    assert [%{"message" => %{"tool_calls" => [_]}}] = answer["choices"]
  end

  test "the list of the tools is at an address of the run's own, which refuses a call", ctx do
    url = server(ctx)
    asked = Task.async(fn -> post(url, ask("HANG", %{"tools" => @tools})) end)
    assert until(fn -> File.exists?(Path.join(ctx.tmp_dir, "tools")) end)
    assert "--mcp-config" in String.split(given(ctx, "args"), "\n")
    %{"mcpServers" => %{"t" => %{"type" => "http", "url" => at}}} = ctx |> given("tools") |> JSON.decode!()

    rpc = fn method, params ->
      body = JSON.encode!(%{"jsonrpc" => "2.0", "id" => 1, "method" => method, "params" => params})
      {:ok, 200, answer} = HTTP.fetch("POST", at, [], body)
      JSON.decode!(answer)
    end

    assert %{"result" => %{"protocolVersion" => "v"}} = rpc.("initialize", %{"protocolVersion" => "v"})
    assert %{"result" => %{"tools" => [read, now]}} = rpc.("tools/list", %{})

    assert %{"name" => "read", "description" => "Reads a file.", "inputSchema" => %{"properties" => %{"path" => _}}} =
             read

    assert %{"name" => "now", "inputSchema" => %{"type" => "object"}} = now
    assert %{"error" => _} = rpc.("tools/call", %{"name" => "read", "arguments" => %{}})
    assert {:ok, 405, _} = HTTP.fetch("POST", String.slice(at, 0..-2//1), [], "{}")
    Task.shutdown(asked, :brutal_kill)
  end

  test "tool_choice", ctx do
    url = server(ctx)
    whole(url, ask("Hi", %{"tools" => @tools, "tool_choice" => "none"}))
    refute "--mcp-config" in String.split(given(ctx, "args"), "\n")
    whole(url, ask("Hi", %{"tools" => @tools, "tool_choice" => "required"}))
    assert given(ctx, "system") =~ "calling one or more of your tools"
    named = %{"type" => "function", "function" => %{"name" => "other"}}
    assert {400, _, _} = post(url, ask("Hi", %{"tools" => @tools, "tool_choice" => named}))
  end

  test "how an answer ends", ctx do
    url = server(ctx)
    ending = fn text -> hd(whole(url, ask(text))["choices"]) end
    assert %{"finish_reason" => "length", "message" => %{"content" => "cut"}} = ending.("LONG")
    assert %{"finish_reason" => "content_filter"} = ending.("REFUSES")
    assert %{"finish_reason" => "stop", "message" => %{"content" => "Whole."}} = ending.("UNSTREAMED")
    # what was passed on cannot be taken back
    {200, _, body} = post(url, ask("BROKEN", %{"stream" => true}))
    assert [%{"choices" => _}, %{"error" => %{"code" => "broken_off"}}] = events(body)
    refute body =~ "[DONE]"
  end

  test "errors have a status and words of our own, streamed or not", ctx do
    url = server(ctx)

    for {text, status, code, words} <- [
          {"LIMIT", 429, "usage_limit", ~r/used up until \d{4}-\d\d-\d\d \d\d:\d\d UTC/},
          {"UNDATED", 429, "usage_limit", ~r/resets Mon 12:00am\.$/},
          {"SIGNEDOUT", 503, "not_signed_in", ~r/not signed in/},
          {"TOOMUCH", 400, "context_length_exceeded", ~r/too long/},
          {"OVERLOADED", 503, "overloaded", ~r/overloaded/},
          {"ODD", 400, "refused", ~r/418/},
          {"EXITS", 502, "claude_code_failed", ~r/exit status 3/}
        ],
        stream <- [false, true] do
      assert {^status, headers, body} = post(url, ask(text, %{"stream" => stream}))
      assert %{"error" => %{"code" => ^code, "message" => message}} = JSON.decode!(body)
      assert message =~ words
      if text == "LIMIT", do: assert(String.to_integer(headers["retry-after"]) in 3500..3600)
    end
  end

  test "no secret of the environment gets into an answer or a log line", ctx do
    {said, log} =
      with_log(fn ->
        url = server(ctx)
        said = for text <- ~w(Hi SIGNEDOUT ODD EXITS CALLS), do: post(url, ask(text))
        [post(url, ask("Hi"), "wrong-key-wrong-key") | said]
      end)

    assert log =~ "claude-haiku-5-5, stop, 432 tokens in"
    for secret <- [@token, "swordfish", "sk-ant-api-other", @key], do: refute(log <> inspect(said) =~ secret)
  end

  test "a request that fails here is a 500, and neither it nor the log says more than where", ctx do
    url = server(ctx)
    path = System.get_env("PATH")
    on_exit(fn -> System.put_env("PATH", path) end)

    {{status, _, body}, log} =
      with_log(fn ->
        # no shell is found, so nothing can be started
        System.put_env("PATH", ctx.tmp_dir)
        post(url, ask("Hi, my secret"))
      end)

    System.put_env("PATH", path)
    assert status == 500
    assert log =~ "a request failed (error, in "
    for secret <- ["my secret", @token, "swordfish"], do: refute(log <> body =~ secret)
    whole(url, ask("Hi"))
  end

  test "no more run at once than may, and the place is free with the answer", ctx do
    url = server(ctx, runs: 1)
    # the program lingers after its calls, and the next request comes at once
    for _ <- 1..3, do: whole(url, ask("CALLS", %{"tools" => @tools}))
    first = Task.async(fn -> post(url, ask("HANG")) end)
    assert until(fn -> File.exists?(Path.join(ctx.tmp_dir, "pid")) end)
    assert {429, %{"retry-after" => _}, body} = post(url, ask("Hi"))
    assert %{"error" => %{"code" => "too_many_runs"}} = JSON.decode!(body)
    Task.shutdown(first, :brutal_kill)
    assert until(fn -> match?({200, _, _}, post(url, ask("Hi"))) end)
  end

  test "past its time a run is stopped, with all that it started", ctx do
    url = server(ctx, seconds: 1)
    assert {504, _, body} = post(url, ask("HANG"))
    assert body =~ "longer than this server allows"
    assert until(fn -> not alive?(ctx, "pid") and not alive?(ctx, "child") end)
    {200, _, body} = post(url, ask("HANG BEGUN", %{"stream" => true}))
    assert [_, %{"error" => %{"code" => "timeout"}}] = events(body)
  end

  test "a client that goes away stops the run and all that it started, also one that will not go", ctx do
    url = server(ctx)

    for text <- ["HANG", "HANG BEGUN", "HANG STUBBORN"] do
      File.rm(Path.join(ctx.tmp_dir, "pid"))
      asked = Task.async(fn -> post(url, ask(text, %{"stream" => true})) end)
      assert until(fn -> File.exists?(Path.join(ctx.tmp_dir, "pid")) end)
      assert alive?(ctx, "pid") and alive?(ctx, "child")
      Task.shutdown(asked, :brutal_kill)
      assert until(fn -> not alive?(ctx, "pid") and not alive?(ctx, "child") end)
      assert until(fn -> folders(ctx) == [] end)
    end
  end

  test "the server takes its runs along when it stops", ctx do
    url = server(ctx)
    spawn(fn -> catch_error(post(url, ask("HANG STUBBORN"))) end)
    assert until(fn -> File.exists?(Path.join(ctx.tmp_dir, "pid")) end)
    stop_supervised!(ClaudeServer)
    refute alive?(ctx, "pid") or alive?(ctx, "child")
    assert folders(ctx) == []
  end
end
