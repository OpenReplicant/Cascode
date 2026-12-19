defmodule Cascode.ACP do
  @moduledoc """
  A client for the Agent Client Protocol, version 1: JSON-RPC 2.0, one message per line, on an agent's stdin and
  stdout.

  A value, like the loop: the process that opens it owns the port and passes each message from it to `handle/2`,
  which returns what the agent said. An agent whose owner dies without closing it is killed. The agent starts with only the environment it is given, plus `PATH` and `LANG`,
  so nothing secret in this process's environment reaches it.
  """

  @version 1
  @enforce_keys [:port]
  defstruct [:port, :guard, next: 1, partial: []]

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

  defp tx(%{port: port}, message) do
    Port.command(port, [Cascode.JSON.encode!(Map.put(message, "jsonrpc", "2.0")), ?\n])
    :ok
  rescue
    # the agent has exited; its exit status is on its way to the owner
    ArgumentError -> :ok
  end

  @doc """
  Reads one message from the port: `{:response, id, {:ok, result} | {:error, error}}`, `{:request, id, method,
  params}`, `{:notification, method, params}`, `{:exit, status}`, or `nil` for part of a line or a line that is not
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
  def close(%__MODULE__{port: port, guard: guard}, grace \\ 2000) do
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
    after
      0 -> :ok
    end
  end
end
