defmodule Cascode.Tier do
  @moduledoc """
  A tier: given an input it answers with an action and a confidence, or abstains.

  Abstaining is always allowed and passes the input to the next tier. A tier is a module and its state, held in the
  loop (`Cascode`):

      @behaviour Cascode.Tier
      def init(opts, taught), do: {:ok, state}       # taught: [{input, answer, source}], oldest first; opts[:hooks]: the loop's
      def decide(input, state), do: {:answer, "refund", 0.9}  # or :abstain
      def learn(input, answer, source, state), do: {:ok, state}   # optional
  """

  @type input :: map
  @type answer :: %{required(String.t()) => term}
  @type taught :: [{input, answer, source :: String.t()}]

  @callback init(opts :: keyword, taught) :: {:ok, state :: term}
  @doc "An answer may add `by`, a map of what in the tier gave it (a skill and its version), for the ledger; so may an abstention."
  @callback decide(input, state :: term) ::
              {:answer, action :: String.t(), confidence :: number | nil}
              | {:answer, action :: String.t(), confidence :: number | nil, by :: map}
              | :abstain
              | {:abstain, by :: map}
  @doc "In place of `decide/2`, for a tier that appends what it does on the way to the ledger; returns the ledger too."
  @callback decide(input, state :: term, Cascode.Ledger.t()) :: {tuple | :abstain, Cascode.Ledger.t()}
  @doc "As `decide/3`, for a tier that also takes up what the ones before it said (the decision's `tried`, in order)."
  @callback decide(input, state :: term, Cascode.Ledger.t(), tried :: [map]) :: {tuple | :abstain, Cascode.Ledger.t()}
  @doc "Told an answer (`%{\"action\" => a, \"confidence\" => c}`) taught by `source`; returns the new state."
  @callback learn(input, answer, source :: String.t(), state :: term) :: {:ok, state :: term}
  @optional_callbacks decide: 2, decide: 3, decide: 4, learn: 4

  @doc "An input's canonical key: its JSON with sorted keys."
  def key(input), do: Cascode.JSON.encode!(input)

  @doc "A tier's name in the ledger: `Cascode.Tier.ExactCache` is `\"exact_cache\"`."
  def name(module), do: module |> Module.split() |> List.last() |> Macro.underscore()

  @doc "A confidence capped at `max`; none stays none."
  def cap(nil, _max), do: nil
  def cap(c, max), do: min(c, max)

  @doc "Replays `taught` through `learn/4` of `module`, from `state`."
  def replay(module, taught, state) do
    Enum.reduce(taught, state, fn {input, answer, source}, s ->
      {:ok, s} = module.learn(input, answer, source, s)
      s
    end)
  end
end
