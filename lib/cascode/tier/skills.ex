defmodule Cascode.Tier.Skills do
  @moduledoc """
  Compiled skills and fast-paths: System 1 skills in the skill standard (SKILL.md plus `system1/`), their triggers
  in an index and their rule and tree fast-paths as match clauses. A stub that abstains until build step 4.
  """
  @behaviour Cascode.Tier
  @impl true
  def init(_opts, _instance), do: {:ok, nil}
  @impl true
  def decide(_input, _state), do: :abstain
end
