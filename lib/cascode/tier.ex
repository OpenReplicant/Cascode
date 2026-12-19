defmodule Cascode.Tier do
  @moduledoc """
  A System 1 tier: given a situation it answers with an action and a confidence, or abstains.

  Abstaining is always allowed and passes the situation to the next tier, and past the last one to System 2.
  Each tier runs as its own process under `Cascode.Tiers`; a tier that is down while it restarts counts as
  abstaining, so the cascade keeps answering.
  """

  @type situation :: map
  @type answer :: {:answer, action :: String.t(), confidence :: float} | :abstain

  @callback decide(situation) :: answer
  @doc "What System 2 (or a person) answered, for tiers that learn from it; the default ignores it."
  @callback learn(situation, action :: String.t(), source :: String.t()) :: :ok
  @optional_callbacks learn: 3

  @doc "A situation's canonical key: its JSON with sorted keys."
  def key(situation), do: Cascode.JSON.encode!(situation)
end
