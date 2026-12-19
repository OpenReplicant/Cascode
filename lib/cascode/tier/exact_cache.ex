defmodule Cascode.Tier.ExactCache do
  @moduledoc """
  Answers an input seen before exactly as it was answered, with the confidence capped (0.85 by default, as in
  Python Cascode's ExactCache). Learns only from the sources it is given (System 2 and people by default). On every
  start it reads what it learnt back from the ledger, so a restart loses nothing.

  Options: `:sources` (default `["system2", "person"]`), `:max_confidence` (default 0.85).
  """
  @behaviour Cascode.Tier

  @impl true
  def init(opts, instance) do
    sources = Keyword.get(opts, :sources, ["system2", "person"])
    max = Keyword.get(opts, :max_confidence, 0.85)

    cache =
      for %{"entry" => %{"kind" => "decision", "tier" => src, "input" => input, "action" => a}} <-
            Cascode.Ledger.entries(instance),
          src in sources,
          into: %{},
          do: {Cascode.Tier.key(input), a}

    {:ok, %{sources: sources, max: max, cache: cache}}
  end

  @impl true
  def decide(input, %{cache: cache, max: max}) do
    case Map.fetch(cache, Cascode.Tier.key(input)) do
      {:ok, action} -> {:answer, action, max}
      :error -> :abstain
    end
  end

  @impl true
  def learn(input, action, source, s) do
    if source in s.sources,
      do: {:ok, %{s | cache: Map.put(s.cache, Cascode.Tier.key(input), action)}},
      else: {:ok, s}
  end
end
