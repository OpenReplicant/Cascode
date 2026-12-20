defmodule Cascode.Source.Timer do
  @moduledoc """
  A source of events at an interval: every `:every` ms it sends the session (`:session`, a name or a pid) an event of
  `:type` (default `"tick"`) from `:source` (default `"timer"`), with `:data` if given. A tick that still waits is replaced
  by the next, so ticks do not pile up behind slow work.

      children = [
        {Cascode.Session, name: :assistant, loop: loop},
        {Cascode.Source.Timer, session: :assistant, every: :timer.minutes(10), type: "idle check"}
      ]

  Start it after the session, under the same supervisor. While the session is not there, its ticks are dropped.
  """
  use GenServer
  alias Cascode.Session

  def start_link(opts) do
    {name, opts} = Keyword.split(opts, [:name])
    GenServer.start_link(__MODULE__, opts, name)
  end

  @impl true
  def init(opts) do
    every = Keyword.fetch!(opts, :every)
    (is_integer(every) and every > 0) || raise ArgumentError, ":every must be a number of ms above 0"
    event = %{"type" => opts[:type] || "tick", "source" => opts[:source] || "timer"}
    event = if Keyword.has_key?(opts, :data), do: Map.put(event, "data", opts[:data]), else: event
    {:ok, _} = Cascode.Event.check(event)
    {:ok, %{session: Keyword.fetch!(opts, :session), every: every, event: event}, {:continue, :wait}}
  end

  @impl true
  def handle_continue(:wait, s) do
    Process.send_after(self(), :tick, s.every)
    {:noreply, s}
  end

  @impl true
  def handle_info(:tick, s) do
    try do
      Session.event(s.session, s.event, replace: true)
    catch
      :exit, _ -> :dropped
    end

    {:noreply, s, {:continue, :wait}}
  end
end
