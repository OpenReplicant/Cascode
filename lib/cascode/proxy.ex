defmodule Cascode.Proxy do
  @moduledoc """
  A proxy actor for a component off the BEAM (an HTTP service, a model provider, a container, a database): its
  digital twin, provisioned from a template for its kind.

  It holds the component's spec and last known state, and its role says how far Cascode can act on it:

  - `:observer` (the default) takes in what the component reports (`report/2`) and keeps its state current;
  - `:health_check` also probes it every `:probe_every_ms` and marks it down after `:fail_after` failures in a row;
  - `:gateway` also passes calls through (`call/2`), so it can enforce a limit (`:limit`, `{calls, window_ms}`)
    and cut or restore traffic.

  A proxy is started through the placement function, like any cell, and restarted when it dies. Its restart means
  reconnect, never restart the remote: a template (`Cascode.Proxy.Template`) can connect, probe and forward, and has
  no way to start, stop or restart the component. A proxy reports what it sees; repairing the component is a change
  to the system, and deciding and approving changes is Morphogen's job, not Cascode's.

      Cascode.Proxy.start({:proxy, "bifrost"}, Cascode.Proxy.Templates.ModelProvider,
        %{intent: "the model gateway", kpis: %{}, role: :observer, endpoint: %{url: "http://bifrost:8080"}})
  """
  use GenServer

  @roles [:observer, :health_check, :gateway]

  @doc "Starts a proxy named `name` from `template` with `spec`, through the placement function."
  def start(name, template, spec), do: Cascode.Placement.start(name, __MODULE__, {name, template, spec})

  def start_link(via, arg), do: GenServer.start_link(__MODULE__, arg, name: via)

  @doc "The component reports its state (any role)."
  def report(name, state) when is_map(state), do: GenServer.cast(Cascode.Placement.via(name), {:report, state})

  @doc "The proxy's view: `%{status: :unknown | :up | :down, last: map, role: role, connected: boolean}`."
  def status(name), do: GenServer.call(Cascode.Placement.via(name), :status)

  @doc "Passes a request through to the component (gateway role only)."
  def call(name, request, timeout \\ 30_000), do: GenServer.call(Cascode.Placement.via(name), {:call, request}, timeout)

  @doc "Stops passing calls through (gateway role)."
  def cut(name), do: GenServer.call(Cascode.Placement.via(name), {:cut, true})

  @doc "Passes calls through again (gateway role)."
  def restore(name), do: GenServer.call(Cascode.Placement.via(name), {:cut, false})

  @impl true
  def init({name, template, spec}) do
    with {:ok, spec} <- Cascode.Cell.check_spec(spec),
         spec = Map.merge(%{role: :observer, endpoint: %{}, probe_every_ms: 5_000, fail_after: 3, limit: nil}, spec),
         true <- spec.role in @roles || {:error, {:bad_role, spec.role}} do
      s = %{
        name: name,
        template: template,
        spec: spec,
        conn: nil,
        status: :unknown,
        last: %{},
        fails: 0,
        cut: false,
        calls: []
      }

      {:ok, connect(s)}
    else
      {:error, reason} -> {:stop, reason}
    end
  end

  # (re)connect only; a failed connect leaves the proxy up with the component marked down, and tries again later
  defp connect(s) do
    case s.template.connect(s.spec.endpoint) do
      {:ok, conn} ->
        emit(s, "proxy.connected", %{})
        schedule_probe(%{s | conn: conn})

      {:error, reason} ->
        Process.send_after(self(), :connect, s.spec.probe_every_ms)
        set_status(s, :down, %{"reason" => inspect(reason)})
    end
  end

  defp schedule_probe(%{spec: %{role: role, probe_every_ms: ms}} = s) when role in [:health_check, :gateway] do
    Process.send_after(self(), :probe, ms)
    s
  end

  defp schedule_probe(s), do: s

  @impl true
  def handle_cast({:report, state}, s) do
    emit(s, "proxy.report", %{"state" => state})
    s = %{s | last: Map.merge(s.last, state)}
    s = if s.spec.role == :observer, do: set_status(s, :up, %{}), else: s
    {:noreply, s}
  end

  @impl true
  def handle_call(:status, _from, s) do
    {:reply, %{status: s.status, last: s.last, role: s.spec.role, connected: s.conn != nil}, s}
  end

  def handle_call({:call, _}, _from, %{spec: %{role: role}} = s) when role != :gateway,
    do: {:reply, {:error, :not_a_gateway}, s}

  def handle_call({:call, _}, _from, %{cut: true} = s), do: {:reply, {:error, :cut}, s}
  def handle_call({:call, _}, _from, %{conn: nil} = s), do: {:reply, {:error, :not_connected}, s}

  def handle_call({:call, request}, _from, s) do
    now = System.monotonic_time(:millisecond)

    case s.spec.limit do
      {max, window} ->
        recent = Enum.filter(s.calls, &(&1 > now - window))

        if length(recent) >= max,
          do: {:reply, {:error, :limited}, %{s | calls: recent}},
          else: forward(request, now, %{s | calls: recent})

      nil ->
        forward(request, now, s)
    end
  end

  def handle_call({:cut, cut}, _from, %{spec: %{role: :gateway}} = s) do
    emit(s, if(cut, do: "proxy.cut", else: "proxy.restored"), %{})
    {:reply, :ok, %{s | cut: cut}}
  end

  def handle_call({:cut, _}, _from, s), do: {:reply, {:error, :not_a_gateway}, s}

  defp forward(request, now, s) do
    {:reply, s.template.forward(s.conn, request), %{s | calls: [now | s.calls]}}
  end

  @impl true
  def handle_info(:connect, %{conn: nil} = s), do: {:noreply, connect(s)}
  def handle_info(:connect, s), do: {:noreply, s}

  def handle_info(:probe, s) do
    s =
      case s.template.probe(s.conn) do
        :ok ->
          set_status(%{s | fails: 0}, :up, %{})

        {:error, reason} ->
          fails = s.fails + 1
          s = %{s | fails: fails}
          if fails >= s.spec.fail_after, do: set_status(s, :down, %{"reason" => inspect(reason)}), else: s
      end

    {:noreply, schedule_probe(s)}
  end

  def handle_info(_msg, s), do: {:noreply, s}

  defp set_status(%{status: status} = s, status, _), do: s

  defp set_status(s, status, extra) do
    emit(s, "proxy.status", Map.put(extra, "status", Atom.to_string(status)))
    %{s | status: status}
  end

  defp emit(s, kind, fields) do
    Cascode.Observe.emit(Map.merge(fields, %{"kind" => kind, "proxy" => Cascode.Cell.Server.label(s.name)}))
  end
end
