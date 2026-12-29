defmodule Cascode.Source.Timer do
  @moduledoc """
  A source of events at an interval or at a time of the day: every `:every` ms, or once a day `:at` a time such as `"08:30"`, it
  sends the session (`:session`, a name or a pid) an event of `:type` (default `"tick"`) from `:source` (default `"timer"`),
  with `:data` if given. A tick that still waits is replaced by the next, so ticks do not pile up behind slow work.

  `:at` is by this machine's clock and time zone (`TZ`, in a container), on `:days` (`~w(mon tue wed thu fri sat sun)`; all). When
  the machine slept through it, it comes on waking, the same day. A timer that starts after the time waits for the next day.

      children = [
        {Cascode.Session, name: :assistant, loop: loop},
        {Cascode.Source.Timer, session: :assistant, every: :timer.minutes(10), type: "idle check"}
      ]

  Start it after the session, under the same supervisor. While the session is not there, its ticks are dropped.
  """
  use GenServer
  alias Cascode.Session

  @days ~w(mon tue wed thu fri sat sun)
  @look Application.compile_env(:cascode, :timer_look_ms, 10_000)

  def start_link(opts) do
    {name, opts} = Keyword.split(opts, [:name])
    GenServer.start_link(__MODULE__, opts, name)
  end

  @impl true
  def init(opts) do
    {every, at} = {opts[:every], opts[:at]}
    every == nil != (at == nil) || raise ArgumentError, "a timer has either :every or :at"
    (every == nil or (is_integer(every) and every > 0)) || raise ArgumentError, ":every must be a number of ms above 0"
    (at == nil or time(at) != nil) || raise ArgumentError, ":at is a time such as 08:30"
    days = opts[:days] || @days
    (days != [] and days -- @days == []) || raise ArgumentError, ":days are some of #{Enum.join(@days, ", ")}"
    event = %{"type" => opts[:type] || "tick", "source" => opts[:source] || "timer"}
    event = if Keyword.has_key?(opts, :data), do: Map.put(event, "data", opts[:data]), else: event
    {:ok, _} = Cascode.Event.check(event)
    clock = opts[:clock] || (&NaiveDateTime.local_now/0)

    s = %{
      session: Cascode.Options.fetch!(opts, :session),
      every: every,
      event: event,
      at: time(at),
      days: days,
      clock: clock
    }

    {:ok, Map.put(s, :done, if(at, do: passed(s))), {:continue, :wait}}
  end

  @doc "The time that a text such as `\"08:30\"` says, or `nil`."
  def time(<<_, _, ?:, _, _>> = text) do
    case Time.from_iso8601(text <> ":00") do
      {:ok, time} -> time
      _ -> nil
    end
  end

  def time(_), do: nil

  @doc "The names of the days, for `:days`."
  def days, do: @days

  # the day whose time has come by now, or `nil` while it has not
  defp passed(s) do
    now = s.clock.()
    today = NaiveDateTime.to_date(now)

    if Enum.at(@days, Date.day_of_week(today) - 1) in s.days and Time.compare(NaiveDateTime.to_time(now), s.at) != :lt,
      do: today
  end

  # looked at often and not waited for in one piece: the clock may be set, change with the season or stand still in between
  @impl true
  def handle_continue(:wait, %{at: %Time{}} = s) do
    Process.send_after(self(), :look, @look)
    {:noreply, s}
  end

  def handle_continue(:wait, s) do
    Process.send_after(self(), :tick, s.every)
    {:noreply, s}
  end

  @impl true
  def handle_info(:look, s) do
    day = passed(s)
    # a day before the last one is a clock that was set back
    if day != nil and (s.done == nil or Date.compare(day, s.done) == :gt),
      do: handle_info(:tick, %{s | done: day}),
      else: {:noreply, s, {:continue, :wait}}
  end

  def handle_info(:tick, s) do
    try do
      Session.event(s.session, s.event, replace: true)
    catch
      :exit, _ -> :dropped
    end

    {:noreply, s, {:continue, :wait}}
  end
end
