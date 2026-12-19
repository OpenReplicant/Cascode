defmodule Cascode.Tier.RuleMatch do
  @moduledoc """
  Rule match: the first rule whose condition holds answers with its action and confidence.

  Rules are data, not code: `rules: [%{"when" => condition, "action" => a, "confidence" => c}]`, with
  `Cascode.Condition`'s conditions. These are the rules a loop is opened with, and they are interpreted; a skill's are
  compiled (`Cascode.FastPath`, `Cascode.Tier.Skills`).
  """
  @behaviour Cascode.Tier

  alias Cascode.FastPath

  @impl true
  def init(opts, _taught) do
    rules = Keyword.get(opts, :rules, [])
    Enum.each(rules, &FastPath.check_rule!/1)
    {:ok, rules}
  end

  @impl true
  def decide(input, rules), do: FastPath.interpret(%{"rules" => rules}, input)
end
