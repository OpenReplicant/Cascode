defmodule Cascode.Condition do
  @moduledoc """
  Conditions over an input, as data: the one condition language of rules, trees and triggers.

  A condition is `%{"field" => "dotted.path", op => value}` with exactly one op, or `%{"all" => [...]}`,
  `%{"any" => [...]}`, `%{"not" => condition}`. The ops are Python Cascode's situation rules plus `matches`:

  - `eq`, `ne`: equal to a JSON value or not; `in`: one of a list;
  - `gt`, `lt`: both sides are numbers and the field is greater or less;
  - `exists`: `true` or `false`, whether the field is there;
  - `matches`: the field is a string the regular expression (PCRE, Unicode) finds a match in.

  A missing field meets no condition but `"exists" => false`. `matches?/2` here is the interpreter; a skill's
  conditions are compiled by `Cascode.FastPath`, which must decide exactly as this does.
  """

  @ops ["exists", "eq", "ne", "in", "gt", "lt", "matches"]

  @doc "Raises `ArgumentError` unless `condition` is well formed."
  def check!(%{"all" => cs} = c) when is_list(cs) and map_size(c) == 1, do: Enum.each(cs, &check!/1)
  def check!(%{"any" => cs} = c) when is_list(cs) and map_size(c) == 1, do: Enum.each(cs, &check!/1)
  def check!(%{"not" => n} = c) when map_size(c) == 1, do: check!(n)

  def check!(%{"field" => path} = c) when is_binary(path) and map_size(c) == 2 do
    [{op, value}] = c |> Map.delete("field") |> Map.to_list()

    ok =
      case op do
        "exists" -> is_boolean(value)
        "in" -> is_list(value)
        op when op in ["gt", "lt"] -> is_number(value)
        "matches" -> is_binary(value) and match?({:ok, _}, Regex.compile(value, "u"))
        op -> op in @ops
      end

    ok || bad!(c)
    :ok
  end

  def check!(c), do: bad!(c)

  defp bad!(c) do
    raise ArgumentError,
          "a condition is a field with exactly one of #{Enum.join(@ops, ", ")}, or one of all, any, not: #{inspect(c)}"
  end

  @doc "Whether `input` meets `condition`."
  def matches?(input, %{"all" => cs}), do: Enum.all?(cs, &matches?(input, &1))
  def matches?(input, %{"any" => cs}), do: Enum.any?(cs, &matches?(input, &1))
  def matches?(input, %{"not" => c}), do: not matches?(input, c)

  def matches?(input, %{"field" => path} = c) do
    got = lookup(input, path)

    cond do
      Map.has_key?(c, "exists") -> got != :missing == c["exists"]
      got == :missing -> false
      Map.has_key?(c, "eq") -> got == c["eq"]
      Map.has_key?(c, "ne") -> got != c["ne"]
      Map.has_key?(c, "in") -> got in c["in"]
      Map.has_key?(c, "gt") -> is_number(got) and is_number(c["gt"]) and got > c["gt"]
      Map.has_key?(c, "lt") -> is_number(got) and is_number(c["lt"]) and got < c["lt"]
      Map.has_key?(c, "matches") -> finds?(Regex.compile!(c["matches"], "u"), got)
      true -> bad!(c)
    end
  end

  @doc "Whether `regex` finds a match in `value`; never in anything but a valid string."
  def finds?(regex, value), do: is_binary(value) and String.valid?(value) and Regex.match?(regex, value)

  @doc "The value at a dotted path, or `:missing`."
  def lookup(input, path), do: walk(input, String.split(path, "."))

  defp walk(v, []), do: v
  defp walk(%{} = m, [k | rest]) when is_map_key(m, k), do: walk(Map.fetch!(m, k), rest)
  defp walk(_, _), do: :missing
end
