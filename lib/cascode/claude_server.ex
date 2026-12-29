defmodule Cascode.ClaudeServer do
  @moduledoc """
  A small server that lets your own programs, on your own machine, use Claude through your own signed-in Claude Code, by
  OpenAI's chat completions API. For each request it starts the program `claude` as it is (`claude -p`, checked with
  2.1.358), with your sign-in, which only `claude` reads.

  It is for one person with their own subscription, for that person's ordinary use. Offering it to others is not allowed:
  Anthropic does not let anyone route other people's requests through a subscription
  (<https://code.claude.com/docs/en/legal-and-compliance>). Anthropic's pages do not mention such a wrapper either way.

      {Cascode.ClaudeServer, key: fn -> System.fetch_env!("CLAUDE_SERVER_KEY") end}

  - `GET /v1/models` and `POST /v1/chat/completions`, streamed or whole, with tools, images and a JSON schema; every caller
    gives `authorization: Bearer KEY`. `GET /health` needs no key.
  - Claude Code gets the request's system messages in place of its own prompt, and no built-in tool, setting, `CLAUDE.md`,
    memory, plugin or MCP server of yours. It works in an empty folder and keeps no session.
  - The request's tools are never run here. Claude is told of them, and what it calls goes back to the caller.

  docs/claude-server.md has the rest: how to start it alone, what of the API it leaves out, what was measured.

  Options:

  - `:key`: what callers must give, 16 characters or more, or a function that returns it. Without it nothing starts.
  - `:ip` (default `{127, 0, 0, 1}`) and `:port` (default 8130; 0 is a free one, see `port/1`).
  - `:models`: the ids that may be asked for (default those of Haiku, Sonnet and Opus).
  - `:runs`: how many may run at once (default 2). One more is refused with 429.
  - `:seconds`: how long one may take (default 600). Then it is stopped, with 504.
  - `:effort`: `low`, `medium`, `high`, `xhigh` or `max`, for a request without `reasoning_effort` (default Claude Code's own).
  - `:program`: the program (default `claude`, found in `PATH`).
  """
  use GenServer
  require Logger
  alias Cascode.{HTTP, JSON}
  alias Cascode.ClaudeServer.{Chat, Run}

  @models ~w(claude-haiku-5-5 claude-sonnet-5-6 claude-opus-5-6)
  @efforts ~w(low medium high xhigh max)
  @options [
    :key,
    ip: {127, 0, 0, 1},
    port: 8130,
    models: @models,
    runs: 2,
    seconds: 600,
    effort: nil,
    program: "claude"
  ]

  def start_link(opts), do: GenServer.start_link(__MODULE__, checked(opts))

  # it waits for the programs it started to be gone
  def child_spec(opts),
    do: %{id: __MODULE__, start: {__MODULE__, :start_link, [opts]}, shutdown: 10_000}

  @doc "The port it listens on."
  def port(server), do: GenServer.call(server, :port)

  @doc "The options that the environment variables `CLAUDE_SERVER_*` give (docs/claude-server.md)."
  def from_env do
    get("KEY") || raise ArgumentError, "set CLAUDE_SERVER_KEY, 16 characters or more"

    [
      # a function, so that no report of a crash holds the key
      key: fn -> get("KEY") end,
      ip: get("IP") && address(get("IP")),
      port: number("PORT"),
      models: get("MODELS") && String.split(get("MODELS"), [",", " "], trim: true),
      runs: number("RUNS"),
      seconds: number("SECONDS"),
      effort: get("EFFORT"),
      program: get("PROGRAM")
    ]
    |> Enum.reject(&(elem(&1, 1) == nil))
  end

  defp get(name) do
    with text when text != nil <- System.get_env("CLAUDE_SERVER_" <> name),
         "" <- String.trim(text),
         do: nil
  end

  defp address(text) do
    case :inet.parse_ipv4strict_address(String.to_charlist(text)) do
      {:ok, ip} -> ip
      _ -> raise ArgumentError, "CLAUDE_SERVER_IP is no IPv4 address: #{text}"
    end
  end

  defp number(name) do
    text = get(name)

    case text && Integer.parse(text) do
      nil -> nil
      {n, ""} -> n
      _ -> raise ArgumentError, "CLAUDE_SERVER_#{name} is no number: #{text}"
    end
  end

  defp checked(opts) do
    opts = opts |> Cascode.Options.validate!(@options) |> Map.new()
    key = if is_function(opts[:key]), do: opts.key.(), else: opts[:key]
    (is_binary(key) and byte_size(key) >= 16) || raise ArgumentError, "it needs a :key of 16 characters or more"

    program =
      System.find_executable(opts.program) ||
        raise ArgumentError, "no such program: #{opts.program}. Install Claude Code, or say where it is"

    for name <- [:runs, :seconds] do
      (is_integer(opts[name]) and opts[name] > 0) || raise ArgumentError, "#{inspect(name)} must be a number above 0"
    end

    opts.effort in [nil | @efforts] || raise ArgumentError, "no such effort: #{opts.effort}"

    # these become arguments of the program, so none may look like a flag
    (opts.models != [] and Enum.all?(opts.models, &(&1 =~ ~r/\A[a-zA-Z0-9][\w.:\[\]-]*\z/))) ||
      raise ArgumentError, "these are no names of models: #{inspect(opts.models)}"

    # only a digest of the key is kept
    %{opts | key: digest(key), program: program}
  end

  defp digest(key), do: :crypto.hash(:sha256, key)

  # ---- which programs run: this process holds them, so that each ends with the connection that asked for it

  @impl true
  def init(opts) do
    Process.flag(:trap_exit, true)
    about = opts |> Map.take([:key, :models, :effort, :program]) |> Map.put(:server, self())
    {listener, port} = HTTP.serve(&serve(&1, &2, about), ip: opts.ip, port: opts.port)
    {:ok, %{listener: listener, port: port, most: opts.runs, time: opts.seconds * 1000, runs: %{}}}
  end

  @impl true
  def handle_call(:port, _from, st), do: {:reply, st.port, st}

  def handle_call(:enter, {pid, _}, st) do
    if Enum.count(st.runs, fn {_, run} -> not run.over end) >= st.most do
      {:reply, :busy, st}
    else
      folder = Path.join(System.tmp_dir!(), "cascode-claude-" <> random())
      Process.monitor(pid)
      Process.send_after(self(), {:late, pid, folder}, st.time)
      {:reply, {:ok, folder}, put_in(st.runs[pid], %{folder: folder, os: nil, late: false, over: false})}
    end
  end

  def handle_call({:opened, os}, {pid, _}, st) do
    if st.runs[pid].late, do: spawn(fn -> stop(os) end)
    {:reply, :ok, put_in(st.runs[pid].os, os)}
  end

  # said before the answer goes out, so that the caller's next request finds the place free
  def handle_call(:over, {pid, _}, st), do: {:reply, :ok, over(pid, st)}
  def handle_call(:late?, {pid, _}, st), do: {:reply, st.runs[pid].late, st}

  @impl true
  def handle_info({:late, pid, folder}, st) do
    case st.runs[pid] do
      %{folder: ^folder, os: os} ->
        spawn(fn -> stop(os) end)
        {:noreply, put_in(st.runs[pid].late, true)}

      _ ->
        {:noreply, st}
    end
  end

  def handle_info({:DOWN, _, _, pid, _}, st), do: {:noreply, over(pid, st)}
  def handle_info({:ended, pid}, st), do: {:noreply, %{st | runs: Map.delete(st.runs, pid)}}
  def handle_info({:EXIT, pid, reason}, %{listener: pid} = st), do: {:stop, reason, st}
  def handle_info(_, st), do: {:noreply, st}

  @impl true
  def terminate(_reason, st) do
    HTTP.stop(st.listener)
    st.runs |> Map.values() |> Task.async_stream(&ended/1, max_concurrency: 64, timeout: 9_000) |> Stream.run()
  end

  # Its place is free at once. The program may take a moment to go: it is told to, and killed after two seconds
  defp over(pid, %{runs: runs} = st) do
    case runs[pid] do
      %{over: false} = run ->
        server = self()

        spawn(fn ->
          ended(run)
          send(server, {:ended, pid})
        end)

        put_in(st.runs[pid].over, true)

      _ ->
        st
    end
  end

  defp ended(run) do
    stop(run.os)
    File.rm_rf(run.folder)
  end

  # Erlang starts a program as the leader of a group of processes, which all that it starts belongs to
  @stop """
  kill -TERM "-$1" 2>/dev/null || exit 0
  for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do kill -0 "-$1" 2>/dev/null || exit 0; sleep 0.1; done
  kill -KILL "-$1" 2>/dev/null
  """
  defp stop(nil), do: :ok
  defp stop(os), do: System.cmd("sh", ["-c", @stop, "sh", Integer.to_string(os)], stderr_to_stdout: true)

  defp random, do: Base.url_encode64(:crypto.strong_rand_bytes(12), padding: false)

  # ---- the API, in the process of each connection

  defp serve(%{method: "GET", path: "/health"}, socket, _about), do: json(socket, 200, %{"status" => "ok"})

  defp serve(request, socket, about) do
    if signed_in?(request.headers["authorization"], about.key),
      do: route(request.method, request.path |> String.split("?") |> hd(), request.body, socket, about),
      else: refuse(socket, {401, "invalid_api_key", "This server wants its key: authorization: Bearer KEY."})
  catch
    # a client that has gone
    :exit, :normal ->
      :ok

    # neither the request nor the reason is logged: both may hold what was asked
    kind, _ ->
      Logger.error("Claude server: a request failed (#{kind}, #{where(__STACKTRACE__)})")
      Process.get(:begun) || refuse(socket, {500, "server_failed", "This server failed. Its log says where."})
  end

  defp where([{module, function, _, _} | _]), do: "in #{inspect(module)}.#{function}"
  defp where(_), do: "nowhere known"

  defp signed_in?("Bearer " <> given, key), do: :crypto.hash_equals(digest(String.trim(given)), key)
  defp signed_in?(_, _), do: false

  defp route("GET", "/v1/models", _body, socket, about) do
    models = for id <- about.models, do: %{"id" => id, "object" => "model", "created" => 0, "owned_by" => "anthropic"}
    json(socket, 200, %{"object" => "list", "data" => models})
  end

  defp route("POST", "/v1/chat/completions", body, socket, about) do
    with {:ok, ask} <- Chat.read(body, about.models, about.effort),
         {:ok, folder} <- enter(about.server) do
      complete(ask, folder, socket, about)
    else
      {:error, why} -> refuse(socket, why)
    end
  end

  defp route(_, _, _, socket, _),
    do: refuse(socket, {404, "not_found", "There is GET /v1/models and POST /v1/chat/completions."})

  defp enter(server) do
    with :busy <- GenServer.call(server, :enter),
         do: {:error, {429, "too_many_runs", "As many requests as may run at once are running. Try again shortly.", 5}}
  end

  defp complete(ask, folder, socket, about) do
    began = System.monotonic_time(:millisecond)
    File.mkdir!(folder)
    File.chmod!(folder, 0o700)
    id = "chatcmpl-" <> random()

    # the answer's head waits for the first word, so that what fails before it has its own status
    say = fn event ->
      if ask.stream do
        Process.get(:begun) ||
          HTTP.start(socket, 200, [{"content-type", "text/event-stream"}, {"cache-control", "no-store"}])

        event(socket, Chat.chunk(id, ask, event, Process.put(:begun, true)))
      end
    end

    opened = &GenServer.call(about.server, {:opened, &1})
    late? = fn -> GenServer.call(about.server, :late?) end
    result = Run.run(ask, folder, about.program, socket, say, opened, late?)
    :ok = GenServer.call(about.server, :over)

    ms = System.monotonic_time(:millisecond) - began
    Logger.info("Claude server: #{ask.model}, #{summary(result)}, #{ms} ms")

    case result do
      {:ok, answer} when ask.stream ->
        say.({:finish, answer.finish})
        if ask.usage, do: event(socket, Chat.usage_chunk(id, ask, answer.usage))
        HTTP.chunk(socket, "data: [DONE]\n\n")

      {:ok, answer} ->
        json(socket, 200, Chat.whole(id, ask, answer))

      {:error, why} ->
        if Process.get(:begun), do: event(socket, Chat.error(why)), else: refuse(socket, why)
    end
  end

  defp summary({:ok, %{usage: u} = a}),
    do: "#{a.finish}, #{u.prompt} tokens in (#{u.cached} cached), #{u.completion} out"

  defp summary({:error, why}), do: "#{elem(why, 0)} #{elem(why, 1)}"

  defp event(socket, data), do: HTTP.chunk(socket, ["data: ", JSON.encode!(data), "\n\n"])

  defp refuse(socket, why) do
    wait = if tuple_size(why) > 3 and elem(why, 3), do: [{"retry-after", elem(why, 3)}], else: []
    json(socket, elem(why, 0), Chat.error(why), wait)
  end

  defp json(socket, status, data, headers \\ []),
    do: HTTP.respond(socket, status, [{"content-type", "application/json"} | headers], JSON.encode!(data))
end
