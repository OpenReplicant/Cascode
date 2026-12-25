defmodule CascodeWeb.Conditions do
  @moduledoc "A condition (`Cascode.Condition`) in words, and as the rows of a form."

  @ops [
    {"eq", "is"},
    {"ne", "is not"},
    {"in", "is one of"},
    {"gt", "is above"},
    {"lt", "is below"},
    {"matches", "matches"},
    {"exists", "is there"}
  ]

  @doc "What a row may ask, with the words for it. \"missing\" is `exists` with false."
  def ops, do: @ops ++ [{"missing", "is not there"}]

  @doc "A condition in words."
  def words(%{"all" => []}), do: "always"
  def words(%{"all" => all}), do: Enum.map_join(all, " and ", &words/1)
  def words(%{"any" => any}), do: "(" <> Enum.map_join(any, " or ", &words/1) <> ")"
  def words(%{"not" => one}), do: "not (" <> words(one) <> ")"
  def words(%{"field" => field, "exists" => there}), do: "#{field} is #{if there, do: "there", else: "not there"}"

  def words(%{"field" => field} = c) do
    [{op, value}] = c |> Map.delete("field") |> Map.to_list()
    {_, said} = List.keyfind(@ops, op, 0)
    "#{field} #{said} #{if op == "in", do: Enum.map_join(value, ", ", &plain/1), else: plain(value)}"
  end

  defp plain(value), do: if(is_binary(value), do: value, else: JSON.encode!(value))

  @doc "The rows of a condition, `{\"all\" | \"any\", [%{\"field\", \"op\", \"value\"}]}`, or `nil` for one that has others within it."
  def rows(%{"all" => all}), do: rows("all", all)
  def rows(%{"any" => any}), do: rows("any", any)
  def rows(%{"field" => _} = one), do: rows("all", [one])
  def rows(_), do: nil

  defp rows(join, all), do: if(Enum.all?(all, &is_map_key(&1, "field")), do: {join, Enum.map(all, &row/1)})

  defp row(%{"field" => field, "exists" => there}),
    do: %{"field" => field, "op" => if(there, do: "exists", else: "missing"), "value" => ""}

  defp row(%{"field" => field} = c) do
    [{op, value}] = c |> Map.delete("field") |> Map.to_list()
    %{"field" => field, "op" => op, "value" => value(op, value)}
  end

  defp value("matches", text), do: text
  defp value("in", list), do: Enum.map_join(list, ", ", &shown/1)
  defp value(_, value), do: shown(value)

  @doc "A value as it is typed: a text as it is, but in quotes where it would be read as something else."
  def shown(value) when is_binary(value) do
    if match?({:ok, _}, JSON.decode(value)) or value != String.trim(value) or value == "" or value =~ ~r/[,"]/,
      do: JSON.encode!(value),
      else: value
  end

  def shown(value), do: JSON.encode!(value)

  @doc "The condition that the rows of a form say, those without a field left out."
  def from(join, rows) do
    all =
      for %{"field" => field} = r <- rows,
          String.trim(field) != "",
          do: leaf(String.trim(field), r["op"], r["value"] || "")

    case all do
      [one] -> one
      all -> %{if(join == "any" and all != [], do: "any", else: "all") => all}
    end
  end

  defp leaf(field, "exists", _), do: %{"field" => field, "exists" => true}
  defp leaf(field, "missing", _), do: %{"field" => field, "exists" => false}
  defp leaf(field, "matches", text), do: %{"field" => field, "matches" => text}

  defp leaf(field, "in", text) do
    list =
      case JSON.decode("[" <> text <> "]") do
        {:ok, list} -> list
        _ -> text |> String.split(",") |> Enum.map(&read(String.trim(&1))) |> Enum.reject(&(&1 == ""))
      end

    %{"field" => field, "in" => list}
  end

  defp leaf(field, op, text), do: %{"field" => field, op => read(String.trim(text))}

  defp read(text), do: with({:error, _} <- JSON.decode(text), do: text, else: ({:ok, value} -> value))
end
