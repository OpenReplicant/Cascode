defmodule Cascode.ACP do
  @moduledoc """
  A client for the Agent Client Protocol, version 1: JSON-RPC 2.0, one message per line, on an agent's stdin and
  stdout.

  A value, like the loop: the process that opens it owns the port and passes each message from it to `handle/2`,
  which returns what the agent said. An agent whose owner dies without closing it is killed. The agent starts with only the environment it is given, plus `PATH` and `LANG`,
  so nothing secret in this process's environment reaches it.

  An agent that something else runs, at a Unix socket, is reached with `connect/1` instead. It is told that nothing more is
  coming with `finish/1`, and is left when the socket closes, which it also does when its owner dies.
  """

  @version 1
  @enforce_keys [:port]
  defstruct [:port, :guard, socket: false, next: 1, partial: []]

  def version, do: @version

  @doc "Starts an agent: `%{cmd:, args:, env: %{name => value}}`, in folder `cwd`."
  def open(%{cmd: cmd, args: args, env: env}, cwd) do
    exe = System.find_executable(cmd) || raise ArgumentError, "no such program: #{cmd}"
    cleared = for {k, _} <- System.get_env(), k not in ["PATH", "LANG"], do: {String.to_charlist(k), false}
    set = for {k, v} <- env, do: {String.to_charlist(k), String.to_charlist(v)}

    port =
      Port.open({:spawn_executable, exe}, [
        :binary,
        :exit_status,
        {:line, 65_536},
        args: args,
        cd: cwd,
        env: cleared ++ set
      ])

    %__MODULE__{port: port, guard: guard(self(), Port.info(port, :os_pid))}
  end

  @doc "Reaches an agent at a Unix socket."
  def connect(path) do
    opts = [:binary, packet: :line, buffer: 1_048_576, active: true]

    with {:ok, socket} <- :gen_tcp.connect({:local, path}, 0, opts, 5000),
         do: {:ok, %__MODULE__{port: socket, socket: true}}
  end

  @doc "Tells an agent at a socket that nothing more is coming; what it still says arrives."
  def finish(%__MODULE__{socket: true, port: socket}), do: :gen_tcp.shutdown(socket, :write)

  # closing the port only closes the agent's stdin, which an agent that hangs does not notice
  defp guard(owner, {:os_pid, pid}) do
    spawn(fn ->
      ref = Process.monitor(owner)

      receive do
        :closed -> :ok
        {:DOWN, ^ref, _, _, _} -> signal("KILL", pid)
      end
    end)
  end

  defp guard(_owner, nil), do: nil

  @doc "Sends a request; returns its id."
  def request(%__MODULE__{next: id} = acp, method, params) do
    tx(acp, %{"id" => id, "method" => method, "params" => params})
    {id, %{acp | next: id + 1}}
  end

  def notify(acp, method, params), do: tx(acp, %{"method" => method, "params" => params})
  def reply(acp, id, result), do: tx(acp, %{"id" => id, "result" => result})
  def refuse(acp, id, code, message), do: tx(acp, %{"id" => id, "error" => %{"code" => code, "message" => message}})

  defp tx(%{port: port, socket: socket}, message) do
    line = [Cascode.JSON.encode!(Map.put(message, "jsonrpc", "2.0")), ?\n]
    if socket, do: :gen_tcp.send(port, line), else: Port.command(port, line)
    :ok
  rescue
    # the agent has exited; its exit status is on its way to the owner
    ArgumentError -> :ok
  end

  @doc """
  The agent's next message to its owner, as `handle/2` takes it, when `message` is one of the agent's; else `nil`.
  """
  def from(%{port: port}, {port, message}), do: message

  def from(%{port: port}, {:tcp, port, line}) do
    case String.split_at(line, -1) do
      {line, "\n"} -> {:data, {:eol, line}}
      _ -> {:data, {:noeol, line}}
    end
  end

  def from(%{port: port}, {:tcp_closed, port}), do: {:exit_status, :closed}
  def from(%{port: port}, {:tcp_error, port, _}), do: {:exit_status, :closed}
  def from(_, _), do: nil

  @doc """
  Reads one message from the port: `{:response, id, {:ok, result} | {:error, error}}`, `{:request, id, method,
  params}`, `{:notification, method, params}`, `{:exit, status}` (`:closed` when a socket closed), or `nil` for part of a line or a line that is not
  JSON-RPC.
  """
  def handle(acp, {:exit_status, status}), do: {{:exit, status}, acp}
  def handle(acp, {:data, {:noeol, part}}), do: {nil, %{acp | partial: [acp.partial, part]}}

  def handle(acp, {:data, {:eol, part}}) do
    event =
      case Cascode.JSON.decode(IO.iodata_to_binary([acp.partial, part])) do
        {:ok, %{"method" => m, "id" => id} = msg} -> {:request, id, m, msg["params"] || %{}}
        {:ok, %{"method" => m} = msg} -> {:notification, m, msg["params"] || %{}}
        {:ok, %{"id" => id, "error" => error}} -> {:response, id, {:error, error}}
        {:ok, %{"id" => id, "result" => result}} -> {:response, id, {:ok, result}}
        _ -> nil
      end

    {event, %{acp | partial: []}}
  end

  @doc "Stops the agent: TERM, then KILL when it has not exited in `grace` ms."
  def close(acp, grace \\ 2000)

  def close(%__MODULE__{port: socket, socket: true}, _grace) do
    :gen_tcp.close(socket)
    flush(socket)
  end

  def close(%__MODULE__{port: port, guard: guard}, grace) do
    if guard, do: send(guard, :closed)

    with {:os_pid, pid} <- Port.info(port, :os_pid) do
      signal("TERM", pid)
      exited?(port, grace) || (signal("KILL", pid) && exited?(port, grace))
    end

    if Port.info(port), do: Port.close(port)
    flush(port)
  rescue
    # the port closed between the check and the close
    ArgumentError -> flush(port)
  end

  defp signal(name, pid), do: System.cmd("kill", ["-" <> name, Integer.to_string(pid)], stderr_to_stdout: true)

  defp exited?(port, grace) do
    receive do
      {^port, {:exit_status, _}} -> true
    after
      grace -> false
    end
  end

  defp flush(port) do
    receive do
      {^port, _} -> flush(port)
      {:tcp, ^port, _} -> flush(port)
      {:tcp_closed, ^port} -> flush(port)
    after
      0 -> :ok
    end
  end
end
