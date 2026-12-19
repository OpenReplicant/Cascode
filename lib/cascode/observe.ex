defmodule Cascode.Observe do
  @moduledoc """
  The Monitor step: every cell, proxy and tier reports here, and each event goes on to `Cascode.Match`.

  Events are JSON-shaped maps with a `"kind"`. This step keeps the last few in memory for inspection; the OTLP/HTTP
  receiver and `:telemetry` handlers that feed it from outside come in build step 6.
  """
  use GenServer

  @keep 200

  def start_link(opts \\ []), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @doc "Reports an event. Never blocks or fails the caller, even while this process restarts."
  def emit(event) when is_map(event), do: GenServer.cast(__MODULE__, {:emit, event})

  @doc "The most recent events, newest first."
  def recent, do: GenServer.call(__MODULE__, :recent)

  @impl true
  def init(_opts), do: {:ok, %{events: [], n: 0}}

  @impl true
  def handle_cast({:emit, event}, s) do
    Cascode.Match.feed(event)
    {:noreply, %{s | events: Enum.take([event | s.events], @keep), n: s.n + 1}}
  end

  @impl true
  def handle_call(:recent, _from, s), do: {:reply, s.events, s}
end
