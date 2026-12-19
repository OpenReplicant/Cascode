defmodule Cascode.TestHelpers do
  @moduledoc false

  @doc "Waits until `f` returns a truthy value (or fails after `ms`), returning it."
  def eventually(f, ms \\ 2_000) do
    deadline = System.monotonic_time(:millisecond) + ms
    loop(f, deadline)
  end

  defp loop(f, deadline) do
    case safe(f) do
      v when v not in [nil, false] ->
        v

      _ ->
        if System.monotonic_time(:millisecond) > deadline, do: raise("condition not met in time")
        Process.sleep(10)
        loop(f, deadline)
    end
  end

  defp safe(f) do
    f.()
  catch
    :exit, _ -> nil
  end

  @doc "Kills a registered process and waits for its supervisor to start a new one; returns the new pid."
  def kill_and_wait(name) do
    old = Process.whereis(name) || raise "#{inspect(name)} is not running"
    ref = Process.monitor(old)
    Process.exit(old, :kill)
    receive do: ({:DOWN, ^ref, :process, ^old, _} -> :ok)
    eventually(fn -> (pid = Process.whereis(name)) && pid != old && Process.alive?(pid) && pid end)
  end
end

defmodule Cascode.TestCell do
  @moduledoc false
  @behaviour Cascode.Cell
  def spec, do: %{intent: "echo a request back, counting them", kpis: %{"p95_ms" => 5}}
  def init(start), do: {:ok, start}
  def handle_request(:count, n), do: {:reply, n, n}
  def handle_request(req, n), do: {:reply, {:echo, req}, n + 1}
end

defmodule Cascode.TestRemote do
  @moduledoc false
  # a stand-in for a component off the BEAM: it counts connects and answers probes as told; nothing can restart it
  use Agent
  def start(healthy \\ true), do: Agent.start(fn -> %{healthy: healthy, connects: 0} end)
  def set_healthy(r, h), do: Agent.update(r, &%{&1 | healthy: h})
  def connects(r), do: Agent.get(r, & &1.connects)
end

defmodule Cascode.TestTemplate do
  @moduledoc false
  @behaviour Cascode.Proxy.Template
  @impl true
  def connect(%{remote: r}) do
    Agent.update(r, &%{&1 | connects: &1.connects + 1})
    {:ok, r}
  end

  @impl true
  def probe(r), do: if(Agent.get(r, & &1.healthy), do: :ok, else: {:error, :unhealthy})
  @impl true
  def forward(_r, req), do: {:ok, {:forwarded, req}}
end
