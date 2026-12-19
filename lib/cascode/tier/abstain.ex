defmodule Cascode.Tier.Abstain do
  @moduledoc "The last tier: it always abstains, which hands the situation to System 2."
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
