defmodule Cascode.Tier.RuleMatch do
  @moduledoc """
  Rule match: the first rule whose condition holds answers with its action and confidence.

  Rules are data, not code: `rules: [%{"when" => condition, "action" => a, "confidence" => c}]`. A condition is
  `%{"field" => "dotted.path", op => value}` with op one of `eq`, `ne`, `in`, `exists`, `gt`, `lt`, or
  `%{"all" => [...]}`, `%{"any" => [...]}`, `%{"not" => condition}`, as in Python Cascode's situation rules.
  Compiling skills' rule and tree fast-paths to match clauses is build step 4.
  """
  @behaviour Cascode.Tier

  @impl true
  def init(opts, _instance) do
    rules = Keyword.get(opts, :rules, [])
    Enum.each(rules, &check!/1)
    {:ok, rules}
  end

  @impl true
  def decide(input, rules) do
    Enum.find_value(rules, :abstain, fn r ->
      if matches?(input, r["when"]), do: {:answer, r["action"], Map.get(r, "confidence", 1.0)}
    end)
  end

  defp check!(%{"when" => w, "action" => a}) when is_map(w) and is_binary(a), do: :ok
  defp check!(r), do: raise(ArgumentError, "a rule needs \"when\" (a condition) and \"action\": #{inspect(r)}")

  @doc "Whether `input` meets `condition`."
  def matches?(input, %{"all" => cs}), do: Enum.all?(cs, &matches?(input, &1))
  def matches?(input, %{"any" => cs}), do: Enum.any?(cs, &matches?(input, &1))
  def matches?(input, %{"not" => c}), do: not matches?(input, c)

  def matches?(input, %{"field" => path} = c) do
    got = lookup(input, String.split(path, "."))

    cond do
      Map.has_key?(c, "exists") -> got != :missing == c["exists"]
      got == :missing -> false
      Map.has_key?(c, "eq") -> got == c["eq"]
      Map.has_key?(c, "ne") -> got != c["ne"]
      Map.has_key?(c, "in") -> got in c["in"]
      Map.has_key?(c, "gt") -> is_number(got) and is_number(c["gt"]) and got > c["gt"]
      Map.has_key?(c, "lt") -> is_number(got) and is_number(c["lt"]) and got < c["lt"]
      true -> raise ArgumentError, "a condition needs one of eq, ne, in, exists, gt, lt, all, any, not: #{inspect(c)}"
    end
  end

  defp lookup(v, []), do: v
  defp lookup(%{} = m, [k | rest]) when is_map_key(m, k), do: lookup(m[k], rest)
  defp lookup(_, _), do: :missing
end
