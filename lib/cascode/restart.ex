defmodule Cascode.Restart do
  @moduledoc """
  Restarts that wait for the names they need.

  When a supervisor is killed outright, its children get the exit signal and stop a moment later, still holding
  their registered names. Its own supervisor restarts it at once, so the new children would find their names taken,
  fail to start, and use up the restart intensity in a burst. A child started through `start_link/2` first waits
  for those names to be released by processes that are on their way out, then starts.
  """

  @wait_ms 5_000

  @doc "A child spec's `:start` for `{m, f, a}` that first waits for `names` to be free."
  def start_link(names, {m, f, a}) do
    Enum.each(names, &await_free/1)
    apply(m, f, a)
  end

  @doc "Waits (up to five seconds) for the process holding `name`, if any, to exit."
  def await_free(name) do
    case Process.whereis(name) do
      nil -> :ok
      pid -> await_exit(pid)
    end
  end

  @doc "Waits (up to five seconds) for `pid` to exit."
  def await_exit(pid) do
    ref = Process.monitor(pid)

    receive do
      {:DOWN, ^ref, :process, ^pid, _} -> :ok
    after
      @wait_ms -> Process.demonitor(ref, [:flush])
    end
  end

  @doc "Wraps a child spec so its start waits for `names`."
  def wrap(%{start: mfa} = spec, names), do: %{spec | start: {__MODULE__, :start_link, [names, mfa]}}
end
