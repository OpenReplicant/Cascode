defmodule Cascode.ClaudeServer.Run do
  @moduledoc """
  One run of `claude -p` for `Cascode.ClaudeServer`, in the process of the connection that asked for it.

  The turns go in on stdin, the system prompt and the address of the request's tools in files of the run's own folder, so none of
  them is an argument that others on the machine can read. A JSON schema is one, since Claude Code takes it no other way.

  Claude Code puts a turn in its place only when the turns before it are in theirs: sent all at once, earlier messages of
  the user end up behind later answers. So each message of the user waits for the word that the one before it is taken.
  """
  alias Cascode.{HTTP, JSON}
  alias Cascode.ClaudeServer.Chat

  # What `claude` may see of the environment. Its sign-in is among them: these are never read here, only left in place.
  # No key of Anthropic's API is, with which it would no longer use the subscription, nor another address for it.
  @kept ~w(PATH HOME USER LOGNAME LANG LC_ALL LC_CTYPE TZ CLAUDE_CODE_OAUTH_TOKEN CLAUDE_CONFIG_DIR) ++
          ~w(HTTPS_PROXY HTTP_PROXY NO_PROXY https_proxy http_proxy no_proxy NODE_EXTRA_CA_CERTS SSL_CERT_FILE SSL_CERT_DIR)

  @set %{
    "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC" => "1",
    "DISABLE_AUTOUPDATER" => "1",
    "CLAUDE_CODE_DISABLE_CLAUDE_MDS" => "1",
    "CLAUDE_CODE_DISABLE_AUTO_MEMORY" => "1",
    "CLAUDE_CODE_DISABLE_ATTACHMENTS" => "1",
    "ENABLE_CLAUDEAI_MCP_SERVERS" => "false",
    # every tool of the request is told at once, not looked for
    "ENABLE_TOOL_SEARCH" => "false",
    # a conversation that is too long is an error, not one that was shortened
    "DISABLE_COMPACT" => "1",
    # the caller may try again itself
    "CLAUDE_CODE_MAX_RETRIES" => "2",
    # one length for all marks: the API refuses a longer one after a shorter one
    "CLAUDE_CODE_PROMPT_CACHE_TTL" => "5m"
  }

  # its stderr is dropped: what a program says there is nobody's to pass on
  @quiet ~s(exec "$0" "$@" 2>/dev/null)

  @doc """
  Runs `ask` (`Chat.read/3`) in `folder`. `say` gets `{:text, text}`, `{:call, n, id, name}` and `{:arguments, n, json}` as they
  come. `opened` is told the program's number, `late?` says whether it was stopped for its time. Returns `{:ok, %{text:, calls:,
  finish:, usage:}}` or `{:error, {status, code, words}}` with the seconds to wait as a fourth when they are known. The caller's
  process ends when `socket` is closed from the other side.
  """
  def run(ask, folder, program, socket, say, opened, late?) do
    work = Path.join(folder, "work")
    File.mkdir!(work)
    File.write!(Path.join(folder, "system.txt"), ask.system)
    tools = if ask.tools != [], do: serve_tools(ask.tools, folder)

    port =
      Port.open({:spawn_executable, System.find_executable("sh")}, [
        :binary,
        :exit_status,
        {:line, 65_536},
        args: ["-c", @quiet, program | arguments(ask, folder)],
        cd: work,
        env: environment(ask, folder)
      ])

    with {:os_pid, os} <- Port.info(port, :os_pid), do: opened.(os)
    # a client that no longer reads counts as gone
    :inet.setopts(socket, active: :once, send_timeout: 30_000, send_timeout_close: true)

    st = %{ask: ask, port: port, socket: socket, say: say, late?: late?, feed: ask.lines, part: [], text: [], calls: []}
    st = Map.merge(st, %{usage: nil, stop: nil, said: false, error: nil, limit: nil})

    try do
      st |> feed() |> listen()
    after
      if tools, do: HTTP.stop(tools)
    end
  end

  @doc "The arguments of `claude`."
  def arguments(ask, folder) do
    ~w(-p --input-format stream-json --output-format stream-json --verbose --include-partial-messages) ++
      ~w(--no-session-persistence --strict-mcp-config --disable-slash-commands --permission-prompts none) ++
      ["--setting-sources", "", "--tools", "", "--model", ask.model] ++
      ["--system-prompt-file", Path.join(folder, "system.txt")] ++
      if(ask.tools != [], do: ["--mcp-config", Path.join(folder, "tools.json")], else: []) ++
      if(ask.effort, do: ["--effort", ask.effort], else: []) ++
      if(ask.schema, do: ["--json-schema", JSON.encode!(ask.schema)], else: [])
  end

  defp environment(ask, folder) do
    # The names alone, from a process of their own: no value is kept in this one, where a report of a crash could show it
    names = Task.await(Task.async(fn -> for {name, _} <- System.get_env(), do: :binary.copy(name) end))

    # what it writes beside its answer goes with the folder
    own = %{"TMPDIR" => folder, "CLAUDE_CODE_TMPDIR" => folder, "XDG_CACHE_HOME" => folder}
    own = if ask.most, do: Map.put(own, "CLAUDE_CODE_MAX_OUTPUT_TOKENS", Integer.to_string(ask.most)), else: own
    set = Map.merge(@set, own)

    for(name <- names, name not in @kept, not is_map_key(set, name), do: {String.to_charlist(name), false}) ++
      for {name, value} <- set, do: {String.to_charlist(name), String.to_charlist(value)}
  end

  # ---- the request's tools, as an MCP server that lists them and runs none

  defp serve_tools(tools, folder) do
    path = "/" <> Base.url_encode64(:crypto.strong_rand_bytes(24), padding: false)

    {server, port} =
      HTTP.serve(fn
        %{method: "POST", path: ^path, body: body}, socket -> tools_answer(JSON.decode(body), tools, socket)
        _, socket -> HTTP.respond(socket, 405, [], "")
      end)

    server_of = %{"type" => "http", "url" => "http://127.0.0.1:#{port}#{path}"}
    File.write!(Path.join(folder, "tools.json"), JSON.encode!(%{"mcpServers" => %{"t" => server_of}}))
    server
  end

  defp tools_answer({:ok, %{"id" => id, "method" => method} = request}, tools, socket) do
    answer =
      case method do
        "initialize" ->
          version = get_in(request, ["params", "protocolVersion"]) || "2025-06-18"
          info = %{"name" => "cascode", "version" => "0.1.0"}
          %{"result" => %{"protocolVersion" => version, "capabilities" => %{"tools" => %{}}, "serverInfo" => info}}

        "tools/list" ->
          %{"result" => %{"tools" => tools}}

        "ping" ->
          %{"result" => %{}}

        _ ->
          %{"error" => %{"code" => -32_601, "message" => "nothing runs here"}}
      end

    body = JSON.encode!(Map.merge(answer, %{"jsonrpc" => "2.0", "id" => id}))
    HTTP.respond(socket, 200, [{"content-type", "application/json"}], body)
  end

  defp tools_answer(_, _, socket), do: HTTP.respond(socket, 202, [], "")

  # ---- what goes in: up to the next message of the user

  defp feed(st) do
    {before, rest} = Enum.split_while(st.feed, &(&1["type"] != "user"))
    {next, rest} = Enum.split(rest, 1)
    for line <- before ++ next, do: Port.command(st.port, [JSON.encode!(line), ?\n])
    %{st | feed: rest}
  rescue
    # it has exited; its exit status is on its way
    ArgumentError -> st
  end

  # ---- what comes out

  defp listen(%{port: port, socket: socket} = st) do
    receive do
      {^port, {:data, {:noeol, part}}} ->
        listen(%{st | part: [st.part, part]})

      {^port, {:data, {:eol, part}}} ->
        line = IO.iodata_to_binary([st.part, part])
        st = %{st | part: []}

        case JSON.decode(line) do
          {:ok, %{} = event} -> with %{} = st <- take(event, st), do: listen(st)
          _ -> listen(st)
        end

      {^port, {:exit_status, status}} ->
        if st.late?.(),
          do: failed(504, "timeout", "Claude Code took longer than this server allows."),
          else: failed(502, "claude_code_failed", "Claude Code ended without an answer (exit status #{status}).")

      {:tcp_closed, ^socket} ->
        exit(:normal)

      {:tcp_error, ^socket, _} ->
        exit(:normal)

      {:tcp, ^socket, _} ->
        :inet.setopts(socket, active: :once)
        listen(st)
    end
  end

  # each returns the state, or the result

  defp take(%{"type" => "stream_event", "event" => event}, st), do: stream(event, st)
  defp take(%{"type" => "assistant", "error" => error}, st) when is_binary(error), do: %{st | error: error}

  defp take(%{"type" => "rate_limit_event", "rate_limit_info" => %{"status" => "rejected"} = info}, st),
    do: %{st | limit: info["resetsAt"] || true}

  defp take(%{"type" => "result"} = result, st) do
    cond do
      result["is_error"] == true or result["subtype"] != "success" -> why(result, st)
      # a message was taken, and the next may go in
      st.feed != [] -> feed(st)
      st.ask.schema -> structured(result, st)
      true -> plain(result, st)
    end
  end

  defp take(_, st), do: st

  # a message that broke off is asked for again by Claude Code itself; what was passed on cannot be taken back
  defp stream(%{"type" => "message_start"}, %{said: true}),
    do: failed(502, "broken_off", "Claude's answer broke off.")

  defp stream(%{"type" => "content_block_start", "index" => at, "content_block" => %{"type" => "tool_use"} = block}, st) do
    prefix = Chat.prefix()

    case block["name"] do
      ^prefix <> name when st.calls == [] or not st.ask.one_call ->
        st = said({:call, length(st.calls), block["id"], name}, st)
        %{st | calls: st.calls ++ [%{at: at, id: block["id"], name: name, arguments: ""}]}

      # with a schema, the answer itself is such a call
      _ ->
        st
    end
  end

  defp stream(%{"type" => "content_block_delta", "delta" => %{"type" => "text_delta", "text" => text}}, st) do
    if st.ask.schema || text == "", do: st, else: said({:text, text}, %{st | text: [st.text, text]})
  end

  defp stream(%{"type" => "content_block_delta", "index" => at, "delta" => %{"partial_json" => json}}, st),
    do: argue(st, at, json)

  # a call without arguments still has an object
  defp stream(%{"type" => "content_block_stop", "index" => at}, st) do
    if Enum.any?(st.calls, &(&1.at == at and &1.arguments == "")), do: argue(st, at, "{}"), else: st
  end

  defp stream(%{"type" => "message_delta"} = event, st),
    do: %{st | stop: event["delta"]["stop_reason"], usage: event["usage"]}

  # Claude Code would go on from here by itself: with the calls, or with more of an answer that reached its length
  defp stream(%{"type" => "message_stop"}, %{calls: [_ | _]} = st), do: done("tool_calls", st.usage, st)
  defp stream(%{"type" => "message_stop"}, %{stop: "max_tokens"} = st), do: done("length", st.usage, st)
  defp stream(_, st), do: st

  defp argue(st, at, json) do
    case Enum.find_index(st.calls, &(&1.at == at)) do
      n when n == nil or json == "" ->
        st

      n ->
        st = said({:arguments, n, json}, st)
        %{st | calls: List.update_at(st.calls, n, &%{&1 | arguments: &1.arguments <> json})}
    end
  end

  defp said(event, st) do
    st.say.(event)
    %{st | said: true}
  end

  defp plain(result, st) do
    text = result["result"]
    # an answer that did not come in parts
    st = if not st.said and text not in [nil, ""], do: said({:text, text}, %{st | text: text}), else: st
    done(if(st.stop == "refusal", do: "content_filter", else: "stop"), result["usage"], st)
  end

  defp structured(%{"structured_output" => value} = result, st) do
    text = JSON.encode!(value)
    done("stop", result["usage"], said({:text, text}, %{st | text: text}))
  end

  defp structured(_, _), do: failed(502, "no_structured_output", "Claude gave no answer that fits the JSON schema.")

  defp done(finish, usage, st) do
    usage = usage || %{}
    count = fn name -> usage[name] || 0 end
    cached = count.("cache_read_input_tokens")

    usage = %{
      prompt: count.("input_tokens") + count.("cache_creation_input_tokens") + cached,
      cached: cached,
      completion: count.("output_tokens"),
      thinking: get_in(usage, ["output_tokens_details", "thinking_tokens"]) || 0
    }

    calls = for c <- st.calls, do: Map.delete(c, :at)
    {:ok, %{text: IO.iodata_to_binary(st.text), calls: calls, finish: finish, usage: usage}}
  end

  # ---- why there is no answer, in words of our own: those of Claude Code may name what is on this machine

  defp why(result, st) do
    status = result["api_error_status"]
    text = to_string(result["result"])

    cond do
      st.error == "rate_limit" or status == 429 or st.limit ->
        limited(st.limit, text)

      st.error == "authentication_failed" or status == 401 ->
        signed_out()

      st.error in ~w(oauth_org_not_allowed account_on_hold billing_error) ->
        not_allowed(st.error)

      result["terminal_reason"] == "prompt_too_long" ->
        failed(400, "context_length_exceeded", "The conversation is too long for this model.")

      st.error == "model_not_found" ->
        failed(404, "model_not_found", "Claude Code does not know this model, or this account may not use it.")

      result["subtype"] == "error_max_structured_output_retries" ->
        structured(nil, nil)

      status == 529 ->
        failed(503, "overloaded", "Claude is overloaded. Try again shortly.", 10)

      is_integer(status) and status in 400..499 ->
        failed(400, "refused", "Claude's API refused the request (#{status}).")

      true ->
        failed(502, "claude_code_failed", "Claude Code could not get an answer#{if status, do: " (#{status})"}.")
    end
  end

  defp signed_out do
    failed(
      503,
      "not_signed_in",
      "Claude Code is not signed in where this server runs, or its sign-in has ended. Sign in there with `claude`, " <>
        "or start the server with CLAUDE_CODE_OAUTH_TOKEN from `claude setup-token`."
    )
  end

  defp not_allowed(error), do: failed(503, error, "This Claude account cannot be used here now (#{error}).")

  defp limited(at, _) when is_integer(at) do
    {:ok, until} = DateTime.from_unix(at)
    seconds = max(at - System.os_time(:second), 1)
    words = "The limit of the Claude subscription is used up until #{Calendar.strftime(until, "%Y-%m-%d %H:%M")} UTC."
    failed(429, "usage_limit", words, seconds)
  end

  # `You've hit your session limit · resets 3:45pm`, in the time of the machine
  defp limited(_, text) do
    case Regex.run(~r/limit · resets ([A-Za-z0-9: ]{1,30})/u, text) do
      [_, at] ->
        failed(429, "usage_limit", "The limit of the Claude subscription is used up. It resets #{String.trim(at)}.")

      _ ->
        failed(429, "rate_limit", "Claude's API takes no more requests of this account for now.")
    end
  end

  defp failed(status, code, words), do: {:error, {status, code, words}}
  defp failed(status, code, words, seconds), do: {:error, {status, code, words, seconds}}
end
