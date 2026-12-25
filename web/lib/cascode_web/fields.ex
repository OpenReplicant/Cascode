defmodule CascodeWeb.Fields do
  @moduledoc "The fields of a type of event as a form, and what was filled in as an event (`Cascode.Environment.Fields`)."

  @doc "One entry for each thing to fill in: `%{path, name, kind, choices, required, about}`; `path` as a rule names it, and a choice
  is `{value, text}`."
  def of(nil), do: [%{path: "data", name: "data", kind: :json, choices: nil, required: false, about: "a JSON object"}]
  def of(schema), do: inside(schema, "data")

  defp inside(schema, at) do
    required = schema["required"] || []

    for {name, s} <- schema |> Map.get("properties", %{}) |> Enum.sort_by(&{elem(&1, 0) not in required, elem(&1, 0)}),
        path = "#{at}.#{name}",
        one <-
          if(s["type"] == "object" and s["properties"],
            do: inside(s, path),
            else: [leaf(name, path, s, name in required)]
          ),
        do: one
  end

  defp leaf(name, path, s, required) do
    kind =
      case s["type"] do
        _ when is_map_key(s, "enum") -> :choice
        "boolean" -> :choice
        type when type in ~w(number integer) -> :number
        "string" -> :text
        _ -> :json
      end

    choices = s["enum"] || if s["type"] == "boolean", do: [true, false]

    %{
      path: path,
      name: name,
      kind: kind,
      choices: choices && Enum.map(choices, &{JSON.encode!(&1), shown(&1)}),
      required: required,
      about: about(s)
    }
  end

  @doc "A schema in a few words."
  def about(s) do
    span =
      case {s["minimum"], s["maximum"]} do
        {nil, nil} -> nil
        {low, nil} -> "from #{low}"
        {nil, high} -> "up to #{high}"
        {low, high} -> "#{low} to #{high}"
      end

    choice = s["enum"] && Enum.map_join(s["enum"], " or ", &shown/1)
    most = s["maxLength"] && "at most #{s["maxLength"]} characters"
    [s["title"] || s["description"], choice || s["type"], span, most] |> Enum.filter(& &1) |> Enum.join(", ")
  end

  defp shown(value), do: if(is_binary(value), do: value, else: JSON.encode!(value))

  @doc """
  The data that a form holds, by path. What is not filled in is left out, and what is not a number or JSON stays the text that
  it is, so that the environment says what is wrong with it.
  """
  def data(schema, filled) do
    Enum.reduce(of(schema), %{}, fn f, data ->
      case value(f.kind, filled[f.path] || "") do
        :none -> data
        {:ok, value} when f.path == "data" -> value
        {:ok, value} -> put(data, f.path |> String.split(".") |> tl(), value)
      end
    end)
  end

  defp value(_, ""), do: :none
  defp value(:text, text), do: {:ok, text}
  defp value(_, text), do: with({:error, _} <- JSON.decode(text), do: {:ok, text})

  defp put(map, [name], value), do: Map.put(map, name, value)
  defp put(map, [name | rest], value), do: Map.put(map, name, put(map[name] || %{}, rest, value))
end
