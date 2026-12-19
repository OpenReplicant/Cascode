defmodule Cascode.Triggers do
  @moduledoc """
  When a skill applies, and the in-memory index that finds the one that does.

      {"on": {"field": "env", "in": ["order-desk"]},                      the index key: a field and its values
       "when": {"field": "fields.order_id", "exists": true},              must hold
       "unless": [{"field": "goal", "matches": "(?i)\\\\brefund\\\\b"}],      none may hold
       "priority": 10}

  Only `on` is required. The conditions are `Cascode.Condition`'s. The index looks an input's `on` values up in a map,
  so skills for other inputs cost nothing, and runs the compiled `when` and `unless` of those it finds.
  """

  alias Cascode.{Condition, FastPath}

  @enforce_keys [:paths, :buckets]
  defstruct [:paths, :buckets]

  @type t :: %__MODULE__{paths: [String.t()], buckets: map}

  @doc "Raises `ArgumentError` unless `triggers` are well formed."
  def check!(%{"on" => %{"field" => _, "in" => [_ | _]} = on} = t) do
    Condition.check!(on)
    Condition.check!(condition(t))

    if Map.keys(t) -- ["on", "when", "unless", "priority"] != [] or not is_integer(Map.get(t, "priority", 0)),
      do: raise(ArgumentError, "triggers are on, when, unless and a whole-number priority: #{inspect(t)}")

    :ok
  end

  def check!(t),
    do: raise(ArgumentError, "triggers need \"on\": {\"field\": path, \"in\": [value, ...]}: #{inspect(t)}")

  @doc "Compiles `[{name, triggers}]` to an index."
  @spec index([{String.t(), map}]) :: t
  def index(named) do
    entries =
      for {name, t} <- named do
        check!(t)
        applies = FastPath.compile(%{"rules" => [%{"when" => condition(t), "action" => "applies"}]})
        {t["on"], {name, Map.get(t, "priority", 0), applies}}
      end

    %__MODULE__{
      paths: entries |> Enum.map(fn {on, _} -> on["field"] end) |> Enum.uniq(),
      buckets:
        entries
        |> Enum.flat_map(fn {on, e} -> for v <- Enum.uniq(on["in"]), do: {{on["field"], v}, e} end)
        |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
    }
  end

  @doc """
  The skill that applies to `input`: the one of highest priority. Two or more at that priority are a conflict, and
  neither may run.
  """
  @spec match(t, map) :: {:ok, String.t()} | {:conflict, [String.t()]} | :none
  def match(%__MODULE__{paths: paths, buckets: buckets}, input) do
    applying =
      for path <- paths,
          {name, priority, applies} <- Map.get(buckets, {path, Condition.lookup(input, path)}, []),
          FastPath.decide(applies, input) != :abstain,
          do: {priority, name}

    top = applying |> Enum.map(&elem(&1, 0)) |> Enum.max(fn -> nil end)

    case for {^top, name} <- applying, do: name do
      [] -> :none
      [name] -> {:ok, name}
      names -> {:conflict, Enum.sort(names)}
    end
  end

  defp condition(t) do
    %{"all" => [Map.get(t, "when", %{"all" => []}), %{"not" => %{"any" => Map.get(t, "unless", [])}}]}
  end
end
