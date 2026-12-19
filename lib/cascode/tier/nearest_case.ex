defmodule Cascode.Tier.NearestCase do
  @moduledoc """
  Nearest case: answers from the closest logged case within a distance. A stub that abstains until build step 3,
  whose check is that it decides like Python Cascode's NearestCase on a replayed ledger.
  """
  @behaviour Cascode.Tier
  @impl true
  def init(_opts, _instance), do: {:ok, nil}
  @impl true
  def decide(_input, _state), do: :abstain
end
