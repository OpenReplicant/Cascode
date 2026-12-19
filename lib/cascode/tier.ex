defmodule Cascode.Tier do
  @moduledoc """
  A System 1 tier: given an input it answers with an action and a confidence, or abstains.

  Abstaining is always allowed: it passes the input to the next tier, and past the last one to System 2. A tier is
  a module with state; `Cascode.Tier.Server` runs it as a process under the instance, one per tier.

      @behaviour Cascode.Tier
      def init(opts), do: {:ok, state}
      def decide(input, state), do: {:answer, "refund", 0.9} | :abstain
      def learn(input, action, source, state), do: {:ok, state}   # optional
  """

  @type input :: map
  @type answer :: {:answer, action :: String.t(), confidence :: number | nil} | :abstain

  @callback init(opts :: keyword, instance :: atom) :: {:ok, state :: term}
  @callback decide(input, state :: term) :: answer
  @doc "Told what System 2 (or a person) answered; a tier that learns returns its new state."
  @callback learn(input, action :: String.t(), source :: String.t(), state :: term) :: {:ok, state :: term}
  @optional_callbacks learn: 4

  @doc "An input's canonical key: its JSON with sorted keys."
  def key(input), do: Cascode.JSON.encode!(input)

  @doc "A tier's name in the ledger: `Cascode.Tier.ExactCache` is `\"exact_cache\"`."
  def name(module), do: module |> Module.split() |> List.last() |> Macro.underscore()

  @doc false
  def server_name(instance, module), do: Module.concat([instance, Tier, List.last(Module.split(module))])
end
