defmodule Cascode.TimerTest do
  # a timer at a time of the day, with a clock that the test sets
  use ExUnit.Case, async: true
  alias Cascode.Source.Timer

  # stands where a session would, and says what it was sent
  defmodule Heard do
    use GenServer
    def init(test), do: {:ok, test}
    def handle_call(message, _, test), do: {:reply, {:ok, 1}, send(test, {:heard, message}) && test}
  end

  setup do
    {:ok, clock} = Agent.start_link(fn -> ~N[2026-12-24 08:29:50] end)
    {:ok, session} = GenServer.start_link(Heard, self())
    %{clock: clock, session: session}
  end

  defp timer(ctx, opts) do
    now = fn -> Agent.get(ctx.clock, & &1) end
    start_supervised!({Timer, [session: ctx.session, clock: now] ++ opts})
  end

  # what a look at that time brings; the looks themselves are ten seconds apart
  defp at(ctx, timer, time) do
    Agent.update(ctx.clock, fn _ -> time end)
    send(timer, :look)
    :sys.get_state(timer)
    receive(do: ({:heard, _} -> true), after: (0 -> false))
  end

  test "it comes once a day, late when the machine slept, and not again when the clock is set back", ctx do
    t = timer(ctx, at: "08:30", type: "morning")
    refute at(ctx, t, ~N[2026-12-24 08:29:59])
    assert at(ctx, t, ~N[2026-12-24 08:30:00])
    refute at(ctx, t, ~N[2026-12-24 08:30:10])
    refute at(ctx, t, ~N[2026-12-24 08:29:00])
    refute at(ctx, t, ~N[2026-12-24 23:59:59])
    refute at(ctx, t, ~N[2026-12-25 00:00:01])
    # asleep at the time
    assert at(ctx, t, ~N[2026-12-25 11:12:00])
    refute at(ctx, t, ~N[2026-12-24 09:00:00])
    # a whole day was slept through: it comes once
    assert at(ctx, t, ~N[2026-12-28 09:00:00])
    refute at(ctx, t, ~N[2026-12-28 09:00:10])
  end

  test "one that starts after the time waits for the next day", ctx do
    Agent.update(ctx.clock, fn _ -> ~N[2026-12-24 09:00:00] end)
    t = timer(ctx, at: "08:30")
    refute at(ctx, t, ~N[2026-12-24 09:00:10])
    assert at(ctx, t, ~N[2026-12-25 08:30:05])
  end

  test "only on its days", ctx do
    # the 24th is a Thursday
    t = timer(ctx, at: "08:30", days: ~w(thu mon))
    assert at(ctx, t, ~N[2026-12-24 08:30:00])
    refute at(ctx, t, ~N[2026-12-25 08:30:00])
    assert at(ctx, t, ~N[2026-12-28 08:30:00])
  end

  test "what is no time or no day is refused at the start" do
    Process.flag(:trap_exit, true)

    for opts <- [[], [every: 5, at: "08:30"], [at: "8:30"], [at: "24:00"], [at: "08:30", days: ["today"]]],
        do: assert({:error, {%ArgumentError{}, _}} = Timer.start_link([session: self()] ++ opts))
  end
end
