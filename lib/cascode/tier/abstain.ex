defmodule Cascode.Tier.Abstain do
  @moduledoc "The last tier: it always abstains, so the decision is left to System 2 (build step 4)."
  @behaviour Cascode.Tier
  @impl true
  def init(_opts, _taught), do: {:ok, nil}
  @impl true
  def decide(_input, _state), do: :abstain
end
