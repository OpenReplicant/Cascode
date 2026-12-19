defmodule Cascode.Placement.Local do
  @moduledoc """
  Placement on this node: a unique-key Registry for names and a DynamicSupervisor for the cells.

  Both sit under one `:rest_for_one` supervisor, so if the Registry dies the cells restart too and register again.
  """
  @behaviour Cascode.Placement

  @registry Cascode.Registry
  @cells Cascode.CellSupervisor

  @impl true
  def child_specs do
    children = [
      {Registry, keys: :unique, name: @registry},
      {DynamicSupervisor, name: @cells, strategy: :one_for_one}
    ]

    [
      %{
        id: __MODULE__,
        type: :supervisor,
        start: {Supervisor, :start_link, [children, [strategy: :rest_for_one, name: __MODULE__]]}
      }
    ]
  end

  @impl true
  def via(name), do: {:via, Registry, {@registry, name}}

  @impl true
  def start_child(spec), do: DynamicSupervisor.start_child(@cells, spec)

  @impl true
  def stop(name) do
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
end
