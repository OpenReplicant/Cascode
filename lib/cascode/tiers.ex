defmodule Cascode.Tiers do
  @moduledoc "Supervises the System 1 tiers and gives their order: exact cache, rule match, nearest case, abstain."
  use Supervisor

  @order [Cascode.Tier.ExactCache, Cascode.Tier.RuleMatch, Cascode.Tier.NearestCase, Cascode.Tier.Abstain]

  def start_link(opts \\ []), do: Supervisor.start_link(__MODULE__, opts, name: __MODULE__)

  @doc "The tiers in the order the cascade asks them."
  def order, do: @order

  @impl true
  def init(_opts) do
    {max_restarts, max_seconds} = Application.fetch_env!(:cascode, :restart_intensity)
    Supervisor.init(@order, strategy: :one_for_one, max_restarts: max_restarts, max_seconds: max_seconds)
  end
end
