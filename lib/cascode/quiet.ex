defmodule Cascode.Quiet do
  @moduledoc """
  Whoever talks comes first. A model on one machine is slow when it does two things at once, so whatever else is asked of it goes through here: one thing at a time, and
  only while nobody talks. When somebody begins, what runs is ended, the model with it, and is done again from its start in the next silence.

      {:ok, quiet} = Cascode.Quiet.start_link()
      :ok = Cascode.Quiet.busy(quiet, true)                          # somebody speaks, or a reply is being written
      :ok = Cascode.Quiet.busy(quiet, false)
      note = Cascode.Quiet.run(quiet, fn -> take_a_note() end, 2)     # waits for the silence

  Options: `:name`, and `:breath` (ms, default 400), how long it has to be quiet before anything begins, so that nothing does between two sentences.
  """
  use GenServer

  def start_link(opts \\ []) do
    {name, opts} = Keyword.split(opts, [:name])
    GenServer.start_link(__MODULE__, opts, name)
  end

  @doc "Somebody talks: `true`. When this returns, nothing of `run/3` runs any more. It is quiet again: `false`."
  @spec busy(GenServer.server(), boolean) :: :ok
  def busy(quiet, busy?) when is_boolean(busy?), do: GenServer.call(quiet, {:busy, busy?})

  @doc """
  Gives what `fun` gives, once it was quiet for long enough. Of several that wait the lowest `rank` goes first, and of one rank who came first. `fun` may be begun more than
  once, so what it changes has to bear that. If it fails, the caller does; if the caller ends, it is dropped. With `nil` for `quiet` it runs at once.
  """
  @spec run(GenServer.server() | nil, (-> result), number) :: result when result: term
  def run(quiet, fun, rank \\ 1)
  def run(nil, fun, _), do: fun.()

  def run(quiet, fun, rank) do
    case GenServer.call(quiet, {:run, rank, fun}, :infinity) do
      {:ok, got} -> got
      {:down, why} -> exit(why)
    end
  end

  @impl true
  def init(opts) do
    opts = Cascode.Options.validate!(opts, breath: 400)
    {:ok, tasks} = Task.Supervisor.start_link()
    {:ok, %{tasks: tasks, breath: opts[:breath], busy: false, timer: nil, waits: [], runs: nil, n: 0}}
  end

  @impl true
  def handle_call({:run, rank, fun}, {pid, _} = from, s) do
    one = %{order: {rank, s.n}, fun: fun, from: from, ref: Process.monitor(pid), task: nil}
    {:noreply, next(%{s | n: s.n + 1, waits: Enum.sort_by([one | s.waits], & &1.order)})}
  end

  def handle_call({:busy, true}, _, s) do
    if s.timer, do: Process.cancel_timer(s.timer)
    s = %{s | busy: true, timer: nil}

    if s.runs do
      stop(s.runs)
      {:reply, :ok, %{s | runs: nil, waits: Enum.sort_by([%{s.runs | task: nil} | s.waits], & &1.order)}}
    else
      {:reply, :ok, s}
    end
  end

  def handle_call({:busy, false}, _, %{busy: true, timer: nil} = s),
    do: {:reply, :ok, %{s | timer: Process.send_after(self(), :quiet, s.breath)}}

  def handle_call({:busy, false}, _, s), do: {:reply, :ok, s}

  @impl true
  def handle_info(:quiet, %{timer: nil} = s), do: {:noreply, s}
  def handle_info(:quiet, s), do: {:noreply, next(%{s | busy: false, timer: nil})}

  def handle_info({ref, got}, %{runs: %{task: %{ref: ref}}} = s) do
    Process.demonitor(ref, [:flush])
    {:noreply, over(s, {:ok, got})}
  end

  def handle_info({:DOWN, ref, _, _, why}, %{runs: %{task: %{ref: ref}}} = s), do: {:noreply, over(s, {:down, why})}

  # who asked is gone
  def handle_info({:DOWN, ref, _, _, _}, %{runs: %{ref: ref}} = s) do
    stop(s.runs)
    {:noreply, next(%{s | runs: nil})}
  end

  def handle_info({:DOWN, ref, _, _, _}, s), do: {:noreply, %{s | waits: Enum.reject(s.waits, &(&1.ref == ref))}}
  def handle_info(_, s), do: {:noreply, s}

  defp next(%{busy: false, runs: nil, waits: [one | rest]} = s),
    do: %{s | waits: rest, runs: %{one | task: Task.Supervisor.async_nolink(s.tasks, one.fun)}}

  defp next(s), do: s

  defp over(s, got) do
    Process.demonitor(s.runs.ref, [:flush])
    GenServer.reply(s.runs.from, got)
    next(%{s | runs: nil})
  end

  defp stop(%{task: task}), do: Task.shutdown(task, :brutal_kill)
end
