defmodule Cascode.Tier.RuleMatch do
  @moduledoc "Rule match: compiled rule and tree fast-paths (build step 4). A stub: it abstains."
  @behaviour Cascode.Tier
  use GenServer

  def start_link(opts \\ []), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @impl Cascode.Tier
  def decide(situation), do: GenServer.call(__MODULE__, {:decide, situation})

  @impl GenServer
  def init(_opts), do: {:ok, %{}}

  @impl GenServer
  def handle_call({:decide, _situation}, _from, s), do: {:reply, :abstain, s}
end
