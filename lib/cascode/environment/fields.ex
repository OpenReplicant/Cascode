defmodule Cascode.Environment.Fields do
  @moduledoc """
  What an event's `data` may hold, in a small part of [JSON Schema](https://json-schema.org) (2020-12):

      {"type": "object",
       "properties": {"disk": {"type": "number", "minimum": 0, "maximum": 1}, "host": {"type": "string", "maxLength": 80}},
       "required": ["disk"]}

  The keywords are `type` (one of `object`, `array`, `string`, `number`, `integer`, `boolean`), `properties`, `required`,
  `additionalProperties`, `items`, `maxItems`, `enum`, `minimum`, `maximum`, `maxLength`, `title` and `description`. Any
  other is an error, so that nothing seems to be checked that is not.

  One thing differs from the standard: a property that is not named is refused unless `additionalProperties` is `true`,
  since what is let in is written down.
  """

  @types ~w(object array string number integer boolean)
  @all ~w(type enum title description)
  @own %{
    "object" => ~w(properties required additionalProperties),
    "array" => ~w(items maxItems),
    "string" => ~w(maxLength),
    "number" => ~w(minimum maximum),
    "integer" => ~w(minimum maximum),
    "boolean" => []
  }

  @doc "What is wrong with a schema, as `[\"path: why\"]`; none when it is right."
  @spec wrong(term, String.t()) :: [String.t()]
  def wrong(%{"type" => type} = schema, at) when type in @types do
    unknown = for key <- Map.keys(schema) -- (@all ++ @own[type]), do: "#{at}.#{key}: not a keyword for #{type} here"
    unknown ++ Enum.flat_map(schema, fn {key, value} -> keyword(key, value, schema, at) end)
  end

  def wrong(%{"type" => _}, at), do: ["#{at}.type: one of #{Enum.join(@types, ", ")}"]
  def wrong(%{}, at), do: ["#{at}: it needs a \"type\", one of #{Enum.join(@types, ", ")}"]
  def wrong(_, at), do: ["#{at}: a JSON object with a \"type\""]

  defp keyword("properties", %{} = named, _, at),
    do: Enum.flat_map(named, fn {name, schema} -> wrong(schema, "#{at}.properties.#{name}") end)

  defp keyword("items", schema, _, at), do: wrong(schema, "#{at}.items")

  defp keyword("required", names, schema, at) do
    known = if is_map(schema["properties"]), do: Map.keys(schema["properties"]), else: []

    if is_list(names),
      do: for(name <- names -- known, do: "#{at}.required: #{inspect(name)} is not one of its properties"),
      else: ["#{at}.required: a list of names"]
  end

  defp keyword(key, value, _, at) do
    ok =
      case key do
        "enum" -> is_list(value) and value != []
        "additionalProperties" -> is_boolean(value)
        key when key in ~w(maxItems maxLength) -> is_integer(value) and value >= 0
        key when key in ~w(minimum maximum) -> is_number(value)
        key when key in ~w(title description) -> is_binary(value)
        "properties" -> false
        _ -> true
      end

    if ok, do: [], else: ["#{at}.#{key}: not a value it can have"]
  end

  @doc "Why `value` does not fit, as `[\"path: why\"]`; none when it does. The value itself is never in it."
  @spec misfits(term, map, String.t()) :: [String.t()]
  def misfits(value, schema, at) do
    cond do
      not is?(value, schema["type"]) ->
        ["#{at}: not #{article(schema["type"])}"]

      schema["enum"] && value not in schema["enum"] ->
        ["#{at}: not one of #{Enum.map_join(schema["enum"], ", ", &JSON.encode!/1)}"]

      true ->
        inside(value, schema, at)
    end
  end

  defp inside(value, %{"type" => "object"} = schema, at) do
    known = schema["properties"] || %{}
    missing = for name <- schema["required"] || [], not is_map_key(value, name), do: "#{at}.#{name}: missing"

    strange =
      if schema["additionalProperties"] == true,
        do: [],
        else:
          for(
            name <- Map.keys(value) -- Map.keys(known),
            do: "#{at}.#{String.slice(name, 0, 60)}: not one of its fields"
          )

    missing ++
      strange ++
      for({name, s} <- known, is_map_key(value, name), why <- misfits(value[name], s, "#{at}.#{name}"), do: why)
  end

  defp inside(value, %{"type" => "array"} = schema, at) do
    cond do
      schema["maxItems"] && length(value) > schema["maxItems"] ->
        ["#{at}: more than #{schema["maxItems"]} items"]

      schema["items"] ->
        value |> Enum.with_index() |> Enum.flat_map(fn {v, i} -> misfits(v, schema["items"], "#{at}.#{i}") end)

      true ->
        []
    end
  end

  defp inside(value, %{"type" => "string", "maxLength" => most}, at),
    do: if(String.length(value) > most, do: ["#{at}: longer than #{most} characters"], else: [])

  defp inside(value, %{"type" => type} = schema, at) when type in ~w(number integer) do
    cond do
      schema["minimum"] && value < schema["minimum"] -> ["#{at}: below #{schema["minimum"]}"]
      schema["maximum"] && value > schema["maximum"] -> ["#{at}: above #{schema["maximum"]}"]
      true -> []
    end
  end

  defp inside(_, _, _), do: []

  defp is?(v, "object"), do: is_map(v)
  defp is?(v, "array"), do: is_list(v)
  defp is?(v, "string"), do: is_binary(v)
  defp is?(v, "number"), do: is_number(v)
  # as the standard has it, 1.0 is one too
  defp is?(v, "integer"), do: is_integer(v) or (is_float(v) and trunc(v) == v)
  defp is?(v, "boolean"), do: is_boolean(v)

  defp article(type) when type in ~w(object array integer), do: "an " <> type
  defp article(type), do: "a " <> type

  @doc "Whether a schema has a field at a path of names."
  def at?(_schema, []), do: true
  def at?(%{"additionalProperties" => true}, _), do: true
  def at?(%{"properties" => %{} = p}, [name | rest]) when is_map_key(p, name), do: at?(p[name], rest)
  def at?(_, _), do: false
end
