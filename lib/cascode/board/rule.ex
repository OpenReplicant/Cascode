defmodule Cascode.Board.Rule do
  @moduledoc """
  What must be so for something to be told: a pattern over several things and the links between them, as data.

      {"late-and-unhappy": {
        "where": [{"as": "invoice", "type": "Invoice", "when": {"field": "props.status", "eq": "late"}},
                  {"as": "customer", "of": "invoice", "link": "billed_to"},
                  {"as": "complaint", "of": "customer", "link": "raised_by", "way": "in", "type": "Complaint",
                   "when": {"field": "props.status", "eq": "open"}}],
        "give": {"type": "invoice.unhappy", "data": {"text": "{invoice.name} is late, and {customer.name} complained: {complaint.name}"}},
        "over": {"type": "invoice.settled"}}}

  - `where`: the first says what it is about, by `type`, `when` (`Cascode.Condition`) or both. Each other goes from the things called `of`
    along a `link`, its `way` `out` (as when it is not said) or `in`, to those of the `type` for which `when` holds, and calls them `as`.
    There has to be one, or with `"none": true` there must be none. This is `where` of a policy of Graphboard, with what its
    `on` begins at as the first.
  - `give`: the event that is sent when it becomes so: its `type`, and `data` in which `{customer.name}` is what a thing says of itself (`id`,
    `type`, `key`, `name`, or a property). Of several things at most ten, with commas between.
  - `over`, if need be: the event for when it stops being so, filled with what was found when it began.
  - `for_ms`, if need be: it is told only once it was so for this long without a break (at most 28 days). `in_time` is then the event for when it
    stopped being so before that; `{so.ms}` in either is how long it was so.

  **An expectation** is such a rule. What is waited for is written on the board before the program acts, and its absence is the pattern:

      {"answered": {
        "where": [{"as": "question", "type": "Question"},
                  {"as": "answer", "of": "question", "link": "answers", "way": "in", "none": true}],
        "for_ms": 86400000,
        "give": {"type": "expectation.missed", "data": {"text": "Nobody answered {question.name}"}},
        "in_time": {"type": "expectation.met", "data": {"ms": "{so.ms}"}}}}

  What goes from the board with nothing having come counts as neither. Time is counted from when the board heard of it, so it begins again when the
  board does.

  **It does not matter what came last.** Each change is followed back through the pattern to the things it may be about, and only those are
  looked at again. A rule tells once of each thing that it becomes so for, and again only after it had stopped being so: a second complaint
  is not told.
  """
  alias Cascode.Condition
  alias Cascode.Board.State

  @given ~w(id type key name)
  @named 10
  @longest 28 * 24 * 3_600_000
  @name ~r/\A[a-z][a-z0-9_]{0,29}\z/

  @doc "Raises `ArgumentError` unless these are rules by name; gives them back."
  def check!(%{} = rules) do
    for {name, rule} <- rules, why = wrong(name, rule), do: raise(ArgumentError, "the rule #{inspect(name)}: #{why}")
    rules
  end

  def check!(_), do: raise(ArgumentError, "rules are a map, by name")

  defp wrong(name, %{"where" => where, "give" => give} = rule) do
    cond do
      not is_binary(name) ->
        "its name is text"

      Map.keys(rule) -- ~w(where give over for_ms in_time) != [] ->
        "it has only `where`, `give`, `over`, `for_ms` and `in_time`"

      why = wrong_where(where) ->
        why

      not told?(give) ->
        "`give` has a `type`, and maybe `data`"

      not (rule["over"] == nil or told?(rule["over"])) ->
        "`over` has a `type`, and maybe `data`"

      not (rule["for_ms"] == nil or rule["for_ms"] in 1..@longest) ->
        "`for_ms` is a whole number of ms, at most 28 days"

      not (rule["in_time"] == nil or (told?(rule["in_time"]) and rule["for_ms"] != nil)) ->
        "`in_time` has a `type`, and goes with `for_ms`"

      true ->
        nil
    end
  end

  defp wrong(_, _), do: "it has `where` and `give`"

  @doc "`nil`, or what is wrong with a `where`."
  def wrong_where([first | rest]) when is_map(first) do
    known? = &(is_binary(&1) and &1 =~ @name and &1 != "so")

    cond do
      Map.keys(first) -- ~w(as type when) != [] or not known?.(first["as"]) or
          not (is_binary(first["type"]) or first["when"] != nil) ->
        "the first of `where` has `as`, and a `type` or a `when`"

      not condition?(first["when"]) ->
        "the `when` of #{first["as"]} is no condition"

      true ->
        Enum.reduce_while(rest, [first["as"]], fn p, before ->
          why =
            cond do
              not (is_map(p) and Map.keys(p) -- ~w(as of link way type when none) == [] and known?.(p["as"]) and
                       is_binary(p["link"])) ->
                "each other of `where` has `as`, `of` and a `link`, and maybe `way`, `type`, `when` and `none`"

              p["of"] not in before ->
                "nothing before it in `where` is called #{inspect(p["of"])}"

              p["as"] in before ->
                "two in `where` are called #{p["as"]}"

              p["way"] not in [nil, "in", "out"] ->
                "`way` is in or out"

              p["none"] not in [nil, true, false] ->
                "`none` is true or false"

              not (p["type"] == nil or is_binary(p["type"])) ->
                "a `type` is text"

              not condition?(p["when"]) ->
                "the `when` of #{p["as"]} is no condition"

              true ->
                nil
            end

          cond do
            why -> {:halt, why}
            # there is none of it, so nothing can go on from there
            p["none"] -> {:cont, before}
            true -> {:cont, [p["as"] | before]}
          end
        end)
        |> then(&if(is_binary(&1), do: &1))
    end
  end

  def wrong_where(_), do: "`where` is a list of at least one"

  defp condition?(nil), do: true

  defp condition?(c) do
    Condition.check!(c)
    true
  rescue
    ArgumentError -> false
  end

  defp told?(%{"type" => type} = t),
    do: is_binary(type) and type != "" and Map.keys(t) -- ~w(type data) == [] and is_map(t["data"] || %{})

  defp told?(_), do: false

  @doc "The ids of the things that the rule may now say something else about, after these changes."
  def about(%{"where" => [first | rest] = where}, state, changes) do
    parts = Map.new(where, &{&1["as"], &1})

    for change <- changes, id <- touched(change, first, rest, parts, state), uniq: true, do: id
  end

  defp touched(%{"what" => "node", "id" => id}, first, rest, parts, state),
    do: Enum.flat_map([first | rest], &back(state, [id], &1, parts))

  defp touched(%{"what" => "edge", "data" => link}, _, rest, parts, state) do
    rest
    |> Enum.filter(&(&1["link"] == link["relation"]))
    |> Enum.flat_map(fn p ->
      back(state, [if(p["way"] == "in", do: link["target"], else: link["source"])], parts[p["of"]], parts)
    end)
  end

  # from things in the place of `p` to those that the pattern begins at. A link on the way that has gone too is a change of its own
  defp back(_, [], _, _), do: []

  defp back(state, ids, %{"of" => of} = p, parts),
    do: back(state, State.along(state, ids, p["link"], if(p["way"] == "in", do: :out, else: :in)), parts[of], parts)

  defp back(_, ids, _, _), do: ids

  @doc "What is found for the thing with this id, by the names of `where`; `nil` when it is not so."
  def found(%{"where" => where}, state, id), do: found(where, state, id)

  def found([first | rest], state, id) do
    with node when node != nil <- state.nodes[id], true <- fits?(node, first) do
      Enum.reduce_while(rest, %{first["as"] => [node]}, fn p, found ->
        ids = Enum.map(found[p["of"]], & &1["id"])
        way = if p["way"] == "in", do: :in, else: :out

        things =
          for id <- State.along(state, ids, p["link"], way), node = state.nodes[id], fits?(node, p), do: node

        case {things, p["none"] == true} do
          {[], true} -> {:cont, found}
          {[_ | _], false} -> {:cont, Map.put(found, p["as"], Enum.sort_by(things, &{&1["name"], &1["id"]}))}
          _ -> {:halt, nil}
        end
      end)
    else
      _ -> nil
    end
  end

  defp fits?(node, p),
    do: (p["type"] == nil or node["type"] == p["type"]) and (p["when"] == nil or Condition.matches?(node, p["when"]))

  @doc "The event of `give`, `over` or `in_time`, filled with what was found, and with `more` attributes."
  def event(%{"type" => type} = told, found, source, id, more \\ %{}) do
    strangers? = found |> Map.values() |> List.flatten() |> Enum.any?(&(&1["untrusted"] == true))
    more = Map.put(more, "subject", id)
    more = if strangers?, do: Map.put(more, "untrusted", true), else: more
    Cascode.Event.new(type, source, fill(told["data"] || %{}, found), more)
  end

  # each `{...}` once: what comes in its place is not looked through again
  defp fill(text, found) when is_binary(text),
    do: Regex.replace(~r/\{([a-z0-9_]+)\.([^{}]+)\}/, text, fn _, who, what -> said(found[who] || [], what) end)

  defp fill(list, found) when is_list(list), do: Enum.map(list, &fill(&1, found))
  defp fill(map, found) when is_map(map), do: Map.new(map, fn {k, v} -> {k, fill(v, found)} end)
  defp fill(other, _), do: other

  defp said(things, what) do
    things
    |> Enum.map(&if(what in @given, do: &1[what], else: &1["props"][what]))
    |> Enum.reject(&(&1 in [nil, ""]))
    |> Enum.uniq()
    |> Enum.take(@named)
    |> Enum.map_join(", ", &if(is_binary(&1), do: &1, else: Cascode.JSON.encode!(&1)))
  end
end
