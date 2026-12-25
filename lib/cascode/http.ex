defmodule Cascode.HTTP do
  @moduledoc """
  The little HTTP/1.1 that Cascode needs, on `:gen_tcp`: a server on 127.0.0.1 and a client for `http://` URLs, and
  `https://` ones (`:ssl`, the certificate checked against the machine's own list).

  One request per connection. Both ends belong to the process that uses them, so stopping that process closes its
  sockets; a model server then stops generating for a run that has ended.
  """

  @max_body 64 * 1024 * 1024

  @doc """
  Serves `handler.(request, socket)` on 127.0.0.1 and a free port, or on the `:ip` and `:port` given, each connection in its own process linked to the
  server's, which is linked to the caller. A request is `%{method:, path:, headers:, body:}` (header names in lower
  case); the handler answers with `respond/4`, or `start/3` and then `chunk/2`. Returns `{pid, port}`.
  """
  def serve(handler, at \\ []) do
    ip = at[:ip] || {127, 0, 0, 1}
    opts = [:binary, ip: ip, active: false, packet: :http_bin, reuseaddr: true, backlog: 64]
    {:ok, listener} = :gen_tcp.listen(at[:port] || 0, opts)
    {:ok, port} = :inet.port(listener)
    pid = spawn_link(fn -> receive(do: (:go -> accept(listener, handler))) end)
    :ok = :gen_tcp.controlling_process(listener, pid)
    send(pid, :go)
    {pid, port}
  end

  @doc "Stops a server and every connection it is serving."
  def stop(pid) do
    ref = Process.monitor(pid)
    Process.unlink(pid)
    Process.exit(pid, :shutdown)
    receive(do: ({:DOWN, ^ref, _, _, _} -> :ok))
  end

  defp accept(listener, handler) do
    {:ok, socket} = :gen_tcp.accept(listener)

    pid =
      spawn_link(fn ->
        receive(do: (:go -> :ok))

        with {:ok, request} <- read_request(socket), do: handler.(request, socket)
        :gen_tcp.close(socket)
      end)

    # a client that has already gone leaves nothing to hand over
    _ = :gen_tcp.controlling_process(socket, pid)
    send(pid, :go)
    accept(listener, handler)
  end

  defp read_request(socket) do
    with {:ok, {:http_request, method, {:abs_path, path}, _}} <- :gen_tcp.recv(socket, 0, 30_000),
         {:ok, headers} <- read_headers(socket, 30_000),
         {length, ""} when length in 0..@max_body//1 <- Integer.parse(Map.get(headers, "content-length", "0")),
         :ok <- :inet.setopts(socket, packet: :raw),
         {:ok, body} <- read_exactly(socket, length, 30_000) do
      {:ok, %{method: to_string(method), path: path, headers: headers, body: body}}
    else
      _ -> :error
    end
  end

  @doc "Answers with a whole body."
  def respond(socket, status, headers, body) do
    start(socket, status, [{"content-length", byte_size(body)} | headers])
    chunk(socket, body)
  end

  @doc "Starts an answer whose body ends when the connection closes."
  def start(socket, status, headers) do
    lines = for {k, v} <- [{"connection", "close"} | headers], do: [k, ": ", to_string(v), "\r\n"]
    chunk(socket, ["HTTP/1.1 ", Integer.to_string(status), " -\r\n", lines, "\r\n"])
  end

  @doc "Sends part of a body; a client that has gone ends the connection's process."
  def chunk(socket, data) do
    case :gen_tcp.send(socket, data) do
      :ok -> :ok
      {:error, _} -> exit(:normal)
    end
  end

  @doc """
  Sends a request and folds the answer: `fun.({:head, status, headers}, acc)` once, then `fun.({:data, bytes}, acc)`
  for each part of the body as it arrives. `timeout` is how long to wait for the next part.
  """
  @spec request(String.t(), String.t(), [{String.t(), String.t()}], iodata, acc, (term, acc -> acc), timeout) ::
          {:ok, acc} | {:error, term}
        when acc: term
  def request(method, url, headers, body, acc, fun, timeout \\ 600_000) do
    %URI{scheme: scheme, host: host, port: port} = uri = URI.parse(url)
    path = (uri.path || "/") <> if(uri.query, do: "?" <> uri.query, else: "")
    length = IO.iodata_length(body)
    headers = [{"host", "#{host}:#{port}"}, {"connection", "close"}, {"content-length", "#{length}"} | headers]
    head = [method, " ", path, " HTTP/1.1\r\n", for({k, v} <- headers, do: [k, ": ", v, "\r\n"]), "\r\n"]

    with {:ok, s} <- connect(scheme, String.to_charlist(host), port) do
      try do
        with :ok <- transport(s).send(s, [head, body]),
             {:ok, status, headers} <- read_head(s, timeout),
             do: read_body(s, headers, fun.({:head, status, headers}, acc), fun, timeout)
      after
        transport(s).close(s)
      end
    end
  end

  @opts [:binary, active: false, packet: :http_bin]
  defp connect("http", host, port), do: :gen_tcp.connect(host, port, @opts, 10_000)

  defp connect("https", host, port) do
    match = [match_fun: :public_key.pkix_verify_hostname_match_fun(:https)]
    tls = [verify: :verify_peer, cacerts: :public_key.cacerts_get(), customize_hostname_check: match, log_level: :error]
    :ssl.connect(host, port, @opts ++ tls, 10_000)
  end

  defp transport(s) when elem(s, 0) == :sslsocket, do: :ssl
  defp transport(_), do: :gen_tcp

  defp options(s, opts), do: if(transport(s) == :ssl, do: :ssl.setopts(s, opts), else: :inet.setopts(s, opts))

  @doc """
  A request to an address that is not trusted to answer well: `{:ok, status, headers, body}` or `{:error, why}`, never a
  crash. `:timeout` is for all of it (default 10,000 ms), and of the body no more than `:most` bytes are read (default
  65,536). It follows no redirect: that is the caller's to decide.
  """
  def ask(method, url, headers, body, opts \\ []) do
    most = opts[:most] || 65_536

    collect = fn
      {:head, status, headers}, _ -> {status, headers, ""}
      {:data, _}, {_, _, got} = all when byte_size(got) >= most -> throw({:enough, all})
      {:data, data}, {status, headers, got} -> {status, headers, got <> data}
    end

    {pid, ref} =
      spawn_monitor(fn ->
        got =
          try do
            request(method, url, headers, body, nil, collect, opts[:timeout] || 10_000)
          catch
            {:enough, all} -> {:ok, all}
            # no report of it: the headers may hold a key
            _, _ -> {:error, :bad_answer}
          end

        exit({:shutdown, got})
      end)

    receive do
      {:DOWN, ^ref, _, _, {:shutdown, {:ok, {status, headers, got}}}} ->
        {:ok, status, headers, binary_part(got, 0, min(byte_size(got), most))}

      {:DOWN, ^ref, _, _, {:shutdown, {:error, why}}} ->
        {:error, why}

      {:DOWN, ^ref, _, _, _} ->
        {:error, :bad_answer}
    after
      opts[:timeout] || 10_000 ->
        Process.exit(pid, :kill)
        receive(do: ({:DOWN, ^ref, _, _, _} -> {:error, :timeout}))
    end
  end

  @doc "Why a request failed, in a few words."
  def why(:timeout), do: "no answer in time"
  def why(:closed), do: "it closed the connection"
  def why(reason) when is_atom(reason) and reason != :bad_answer, do: to_string(:inet.format_error(reason))
  def why({:tls_alert, {kind, _}}), do: "TLS: #{kind}"
  def why(_), do: "not an answer in HTTP"

  @doc "Sends a body and returns the whole answer: `{:ok, status, body}`."
  def fetch(method, url, headers, body, timeout \\ 600_000) do
    collect = fn
      {:head, status, _}, {_, parts} -> {status, parts}
      {:data, data}, {status, parts} -> {status, [parts, data]}
    end

    with {:ok, {status, parts}} <- request(method, url, headers, body, {nil, []}, collect, timeout),
         do: {:ok, status, IO.iodata_to_binary(parts)}
  end

  defp read_head(s, timeout) do
    with {:ok, {:http_response, _, status, _}} <- transport(s).recv(s, 0, timeout),
         {:ok, headers} <- read_headers(s, timeout) do
      if status in 100..199, do: read_head(s, timeout), else: {:ok, status, headers}
    else
      {:error, reason} -> {:error, reason}
      other -> {:error, {:not_http, other}}
    end
  end

  defp read_headers(s, timeout, acc \\ %{}) do
    case transport(s).recv(s, 0, timeout) do
      {:ok, {:http_header, _, name, _, value}} ->
        read_headers(s, timeout, Map.put(acc, name |> to_string() |> String.downcase(), value))

      {:ok, :http_eoh} ->
        {:ok, acc}

      {:error, reason} ->
        {:error, reason}

      other ->
        {:error, {:not_http, other}}
    end
  end

  defp read_body(s, headers, acc, fun, timeout) do
    if String.downcase(Map.get(headers, "transfer-encoding", "")) == "chunked" do
      read_chunks(s, acc, fun, timeout)
    else
      :ok = options(s, packet: :raw)
      left = headers["content-length"] && String.to_integer(headers["content-length"])
      read_rest(s, left, acc, fun, timeout)
    end
  end

  defp read_chunks(s, acc, fun, timeout) do
    :ok = options(s, packet: :line)

    with {:ok, line} <- transport(s).recv(s, 0, timeout),
         {size, _} <- Integer.parse(line, 16) do
      :ok = options(s, packet: :raw)

      if size == 0 do
        {:ok, acc}
      else
        with {:ok, data} <- read_exactly(s, size, timeout),
             {:ok, "\r\n"} <- read_exactly(s, 2, timeout),
             do: read_chunks(s, fun.({:data, data}, acc), fun, timeout)
      end
    else
      :error -> {:error, :bad_chunk}
      {:error, reason} -> {:error, reason}
    end
  end

  defp read_rest(_s, 0, acc, _fun, _timeout), do: {:ok, acc}

  defp read_rest(s, left, acc, fun, timeout) do
    case transport(s).recv(s, 0, timeout) do
      {:ok, data} -> read_rest(s, left && max(left - byte_size(data), 0), fun.({:data, data}, acc), fun, timeout)
      {:error, :closed} when left == nil -> {:ok, acc}
      {:error, reason} -> {:error, reason}
    end
  end

  defp read_exactly(_s, 0, _timeout), do: {:ok, ""}
  defp read_exactly(s, n, timeout), do: transport(s).recv(s, n, timeout)
end
