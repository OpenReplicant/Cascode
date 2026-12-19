defmodule Cascode.Cell.Server do
  @moduledoc "The process that runs a `Cascode.Cell` module. Started only through `Cascode.Placement.start/3`."
  use GenServer

  def start_link(via, {name, module, arg}), do: GenServer.start_link(__MODULE__, {name, module, arg}, name: via)

  @impl true
  def init({name, module, arg}) do
    with {:ok, spec} <- Cascode.Cell.check_spec(module.spec()),
         {:ok, state} <- module.init(arg) do
      Cascode.Observe.emit(%{"kind" => "cell.started", "cell" => label(name), "module" => inspect(module)})
      {:ok, %{name: name, module: module, spec: spec, state: state}}
    else
      {:error, reason} -> {:stop, reason}
      {:stop, reason} -> {:stop, reason}
    end
  end

  @impl true
  def handle_call({:request, request}, _from, %{module: m} = s) do
    t0 = System.monotonic_time(:microsecond)
    result = m.handle_request(request, s.state)
    us = System.monotonic_time(:microsecond) - t0
    Cascode.Observe.emit(%{"kind" => "cell.request", "cell" => label(s.name), "duration_us" => us})

    case result do
      {:reply, reply, state} -> {:reply, reply, %{s | state: state}}
      {:stop, reason, reply, state} -> {:stop, reason, reply, %{s | state: state}}
    end
  end

  def handle_call(:spec, _from, s), do: {:reply, s.spec, s}

  @impl true
  def handle_info(msg, %{module: m} = s) do
    if function_exported?(m, :handle_info, 2) do
      {:noreply, state} = m.handle_info(msg, s.state)
      {:noreply, %{s | state: state}}
    else
      {:noreply, s}
    end
  end

  @doc false
  def label(name) when is_binary(name), do: name
  def label(name), do: inspect(name)
end
