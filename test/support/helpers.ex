defmodule Cascode.TestTier do
  @moduledoc false
  # answers inputs that carry "skill" with that skill's name
  @behaviour Cascode.Tier
  @impl true
  def init(opts, _taught), do: {:ok, Keyword.get(opts, :confidence, 0.9)}
  @impl true
  def decide(%{"skill" => s}, c), do: {:answer, "run:" <> s, c}
  def decide(_, _), do: :abstain
end

defmodule Cascode.TestEmbed do
  @moduledoc false
  # the replay fixture carries its vectors, as the Python recorder's embed function reads them
  def vec(input), do: input["observation"]["vec"]
end
