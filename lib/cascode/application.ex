defmodule Cascode.Application do
  @moduledoc """
  The supervision tree. Each child restarts alone (`:one_for_one`); the ledger comes first and keeps its entries on
  disk, so no restart loses one.

      Cascode.Supervisor
      ├── Cascode.Ledger
      ├── Cascode.Observe
      ├── Cascode.Match
      ├── Cascode.Tiers (ExactCache, RuleMatch, NearestCase, Abstain)
      ├── Cascode.System2
      └── placement (Local: Registry, then the cells' DynamicSupervisor)
  """
  use Application

  @impl true
  def start(_type, _args) do
    {max_restarts, max_seconds} = Application.fetch_env!(:cascode, :restart_intensity)

    children =
      [Cascode.Ledger, Cascode.Observe, Cascode.Match, Cascode.Tiers, Cascode.System2] ++
        Cascode.Placement.child_specs()

    Supervisor.start_link(children,
      strategy: :one_for_one,
      name: Cascode.Supervisor,
      max_restarts: max_restarts,
      max_seconds: max_seconds
    )
  end
end
