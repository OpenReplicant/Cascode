defmodule Cascode.Tier.ExactCache do
  @moduledoc """
  Answers a situation seen before exactly as it was answered, with its confidence capped (0.85, as in Python
  Cascode's ExactCache). Learns only from System 2 and from people. On every start it reads its entries back from
  the ledger, so a restart loses nothing.
  """
  @behaviour Cascode.Tier
  use GenServer

  @sources ["system2", "person"]
  @max_confidence 0.85

  def start_link(opts \\ []), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @impl Cascode.Tier
  def decide(situation), do: GenServer.call(__MODULE__, {:decide, Cascode.Tier.key(situation)})

  @impl Cascode.Tier
  def learn(situation, action, source),
    do: GenServer.call(__MODULE__, {:learn, Cascode.Tier.key(situation), action, source})

  def size, do: GenServer.call(__MODULE__, :size)

  @impl GenServer
  def init(_opts) do
    cache =
      for %{"entry" => %{"kind" => "decision", "tier" => src, "situation" => sit, "action" => a}} <-
            Cascode.Ledger.entries(),
          src in @sources,
          into: %{},
          do: {Cascode.Tier.key(sit), a}

    {:ok, cache}
  end

  @impl GenServer
  def handle_call({:decide, key}, _from, cache) do
    case cache do
      %{^key => action} -> {:reply, {:answer, action, @max_confidence}, cache}
      _ -> {:reply, :abstain, cache}
    end
  end

  def handle_call({:learn, key, action, source}, _from, cache) when source in @sources,
    do: {:reply, :ok, Map.put(cache, key, action)}

  def handle_call({:learn, _, _, _}, _from, cache), do: {:reply, :ok, cache}
  def handle_call(:size, _from, cache), do: {:reply, map_size(cache), cache}
end
