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
      └── placement (Local: Registry, the cells' DynamicSupervisor, a restorer of booked cells)
  """
  use Application

  @impl true
  def start(_type, _args) do
    {max_restarts, max_seconds} = Application.fetch_env!(:cascode, :restart_intensity)
    backend = Cascode.Placement.backend()
    if Code.ensure_loaded?(backend) and function_exported?(backend, :create_book, 0), do: backend.create_book()

    children =
      [
        Cascode.Ledger,
        Cascode.Observe,
        Cascode.Match,
        Cascode.Restart.wrap(Supervisor.child_spec(Cascode.Tiers, []), [Cascode.Tiers | Cascode.Tiers.order()]),
        Cascode.System2
      ] ++
        Cascode.Placement.child_specs()

    Supervisor.start_link(children,
      strategy: :one_for_one,
      name: Cascode.Supervisor,
      max_restarts: max_restarts,
      max_seconds: max_seconds
    )
  end
end
