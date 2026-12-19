defmodule Cascode.Placement.Local do
  @moduledoc """
  Placement on this node: a unique-key Registry for names and a DynamicSupervisor for the cells.

  They sit under one `:rest_for_one` supervisor, after them a restorer. A DynamicSupervisor that dies comes back
  empty, so every cell placed here is also written to a table (`book/0`) that outlives this subtree, and the
  restorer starts the booked cells again whenever the Registry or the DynamicSupervisor restarts. The table is only
  this node's record of what it was asked to run, like a supervisor's child list; what a system should run is not
  Cascode's to decide.
  """
  @behaviour Cascode.Placement
  require Logger

  @registry Cascode.Registry
  @cells Cascode.CellSupervisor
  @book :cascode_placement_book

  @doc """
  Creates the table of placed cells. Called once from `Cascode.Application.start/2`, whose process lives as long as
  the application, so no restart inside the tree loses the table.
  """
  @impl true
  def create_book, do: :ets.new(@book, [:named_table, :public, :set])

  @doc "The placed cells: `[{name, child_spec}]`."
  def book, do: :ets.tab2list(@book)

  @impl true
  def child_specs do
    {max_restarts, max_seconds} = Application.fetch_env!(:cascode, :restart_intensity)

    registry_names = [@registry, Module.concat(@registry, "PIDPartition0")]

    children = [
      Cascode.Restart.wrap(Supervisor.child_spec({Registry, keys: :unique, name: @registry}, []), registry_names),
      {DynamicSupervisor, name: @cells, strategy: :one_for_one, max_restarts: max_restarts, max_seconds: max_seconds},
      %{id: :restorer, start: {Task, :start_link, [&restore/0]}, restart: :transient}
    ]

    [
      %{
        id: __MODULE__,
        type: :supervisor,
        start:
          {Supervisor, :start_link,
           [children, [strategy: :rest_for_one, name: __MODULE__, max_restarts: max_restarts, max_seconds: max_seconds]]}
      }
    ]
  end

  @impl true
  def via(name), do: {:via, Registry, {@registry, name}}

  @impl true
  def start_child(%{id: name} = spec) do
    case DynamicSupervisor.start_child(@cells, spec) do
      {:ok, _} = ok ->
        :ets.insert(@book, {name, spec})
        ok

      other ->
        other
    end
  end

  @impl true
  def stop(name) do
    :ets.delete(@book, name)

    case whereis(name) do
      nil -> {:error, :not_found}
      pid -> DynamicSupervisor.terminate_child(@cells, pid)
    end
  end

  @impl true
  def whereis(name) do
    case Registry.lookup(@registry, name) do
      [{pid, _}] -> pid
      [] -> nil
    end
  end

  @impl true
  def names, do: Registry.select(@registry, [{{:"$1", :_, :_}, [], [:"$1"]}])

  # A cell of the supervisor that just died may still hold its name for a moment; wait for it to go, then start.
  defp restore do
    ours = for {_, pid, _, _} <- DynamicSupervisor.which_children(@cells), do: pid

    for {name, spec} <- book() do
      case whereis(name) do
        nil -> :ok
        pid -> if pid not in ours, do: Cascode.Restart.await_exit(pid)
      end

      case DynamicSupervisor.start_child(@cells, spec) do
        {:ok, _} -> :ok
        {:error, {:already_started, _}} -> :ok
        other -> Logger.error("placement: could not restore #{inspect(name)}: #{inspect(other)}")
      end
    end

    :ok
  end
end
