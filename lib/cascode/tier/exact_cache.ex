defmodule Cascode.Tier.ExactCache do
  @moduledoc """
  Answers an input seen before exactly as it was taught, as Python Cascode's ExactCache does: it learns only from
  the sources it is given (System 2 and people by default), and keeps the taught confidence capped at
  `:max_confidence` (0.85 by default). It starts from everything the ledger says was taught, so a loop opened again
  loses nothing.

  Options: `:sources` (default `["system2", "person"]`), `:max_confidence` (default 0.85).
  """
  @behaviour Cascode.Tier
  alias Cascode.Tier

  @impl true
  def init(opts, taught) do
    s = %{
      sources: Keyword.get(opts, :sources, ["system2", "person"]),
      max: Keyword.get(opts, :max_confidence, 0.85),
      cache: %{}
    }

    {:ok, Tier.replay(__MODULE__, taught, s)}
  end

  @impl true
  def decide(input, %{cache: cache}) do
    case Map.fetch(cache, Tier.key(input)) do
      {:ok, {action, confidence}} -> {:answer, action, confidence}
      :error -> :abstain
    end
  end

  @impl true
  def learn(input, answer, source, s), do: {:ok, if(source in s.sources, do: put(s, input, answer), else: s)}

  defp put(s, input, %{"action" => a} = answer) do
    %{s | cache: Map.put(s.cache, Tier.key(input), {a, Tier.cap(answer["confidence"], s.max)})}
  end
end
