defmodule Cascode.Tier.ExactCache do
  @moduledoc """
  Answers an input seen before exactly as it was taught, as Python Cascode's ExactCache does: it learns only from
  the sources it is given (System 2 and people by default), and keeps the taught confidence capped at
  `:max_confidence` (0.85 by default). It starts from everything the ledger says was taught, so a loop opened again
  loses nothing.

  Options: `:sources` (default `["system2", "person"]`), `:max_confidence` (default 0.85), and `:of`, the part of the input that has
  to be the same, as a dotted path (such as `"data"` of an event, whatever thing it is about); an input without it is passed over.
  """
  @behaviour Cascode.Tier
  alias Cascode.{Condition, Tier}

  @impl true
  def init(opts, taught) do
    s = %{
      sources: Keyword.get(opts, :sources, ["system2", "person"]),
      max: Keyword.get(opts, :max_confidence, 0.85),
      of: opts[:of],
      cache: %{}
    }

    {:ok, Tier.replay(__MODULE__, taught, s)}
  end

  @impl true
  def decide(input, %{cache: cache} = s) do
    case Map.fetch(cache, key(input, s)) do
      {:ok, {action, confidence}} -> {:answer, action, confidence}
      :error -> :abstain
    end
  end

  @impl true
  def learn(input, answer, source, s),
    do: {:ok, if(source in s.sources and key(input, s) != nil, do: put(s, input, answer), else: s)}

  defp put(s, input, %{"action" => a} = answer) do
    %{s | cache: Map.put(s.cache, key(input, s), {a, Tier.cap(answer["confidence"], s.max)})}
  end

  defp key(input, %{of: nil}), do: Tier.key(input)

  # `nil` is no key of an input, and is never kept
  defp key(input, %{of: path}) do
    case Condition.lookup(input, path) do
      :missing -> nil
      part -> Tier.key(part)
    end
  end
end
