defmodule Cascode.Board.State do
  @moduledoc """
  What a `Cascode.Board` holds, as a value: `new/1` starts it, `apply/2` and the other writes give a new one with what changed, and the
  rest asks it something. No process and no clock but the time that is passed in, so the same writes always give the same state.

  A thing is `%{"id", "type", "key", "name", "props"}` and a link `%{"id", "source", "relation", "target", "props"}`, as Graphboard
  has them. A link may come before the things at its ends. A change is `%{"op", "what", "id", "data"}`, and has `"forgotten" => true`
  when the thing was dropped to make room and nothing happened to it in the world. One of op `changed` has what `was` there, and one of a link the `ends`:
  `[type, key]` of each, or nil for one that is not here.

  **One thing, one place.** A thing that was written here has the id `type:key`. When a Graphboard tells of it by an id of its own, that is another name of
  the same thing; so it is with a link of the same source, relation and target. Two things of a Graphboard's stay two. The property `_untrusted` of what is read is the mark `untrusted`.
  """
  alias __MODULE__

  # `keys`: the id of a thing by type and key, and of a link by source, relation and target; `also`: the id here by one that a graph gave, `others`: the reverse
  defstruct nodes: %{},
            links: %{},
            keys: %{},
            also: %{},
            others: %{},
            ends: %{},
            touched: nil,
            at: %{},
            n: 0,
            most: 10_000

  @node ~w(id type key name props)
  @link ~w(id source relation target props)

  @doc "An empty one, which holds at most `most` things."
  def new(most \\ 10_000), do: %State{touched: :gb_sets.new(), most: most}

  ## Writing

  @doc """
  What an event of `Cascode.Source.Graph` says: `{:ok, state, changes}`, or `{:error, why}`. A thing or link that is retired, or no
  longer valid, goes. Of documents nothing is kept. Of a change whose data says `own`, which was sent from here, only the graph's id is learned.
  """
  def apply(state, event, now \\ 0)

  def apply(s, %{"type" => "graph.changes", "data" => %{"count" => count, "changes" => changes}}, now) do
    if count == length(changes),
      do: each(s, changes, &State.apply(&1, &2, now)),
      else:
        {:error, "only #{length(changes)} of #{count} changes came: give the source `quiet: 0, each: 500, limit: 500`"}
  end

  def apply(s, %{"type" => "graph.node." <> op, "subject" => id, "data" => data} = event, now) do
    {s, id, moved} = same(s, id, data)

    cond do
      data["own"] ->
        {:ok, s, moved}

      op == "removed" or gone?(data) ->
        remove(s, id)

      true ->
        with(
          {:ok, node} <- as_node(Map.put(data, "id", id)),
          do: s |> put(mark(node, event), now) |> after_(moved) |> ok()
        )
    end
  end

  def apply(s, %{"type" => "graph.edge." <> op, "subject" => id, "data" => data} = event, now) do
    data = Map.merge(data, Map.new(~w(source target), &{&1, s.also[data[&1]] || data[&1]}))
    {s, id} = same_link(s, id, data)

    cond do
      data["own"] -> {:ok, s, []}
      op == "removed" or gone?(data) -> unlink(s, id)
      true -> with({:ok, link} <- as_link(Map.put(data, "id", id)), do: ok(join(s, mark(link, event), now)))
    end
  end

  def apply(s, %{"type" => "graph.document." <> _}, _), do: {:ok, s, []}

  def apply(_, _, _),
    do: {:error, "not a change of a graph: give the board a `:read` that says what is in such an event"}

  # the id that a thing of a graph's has here. Links that came before this was known move over to it
  defp same(s, id, data) do
    here = "#{data["type"]}:#{data["key"]}"

    cond do
      known = s.also[id] ->
        {s, known, []}

      id == here or is_map_key(s.nodes, id) or s.keys[{data["type"], data["key"]}] != here ->
        {s, id, []}

      true ->
        s = also(s, id, here)
        waiting = for l <- links(s, id), do: s.links[l]
        {:ok, s, moved} = each(s, waiting, &moved(&1, &2, id, here))
        {s, here, moved}
    end
  end

  defp moved(s, link, id, here) do
    {:ok, s, gone} = unlink(s, link["id"])
    link = Map.merge(link, Map.new(~w(source target), &{&1, if(link[&1] == id, do: here, else: link[&1])}))
    {s, new} = join(s, link, elem(s.at[here], 1))
    {:ok, s, gone ++ new}
  end

  defp same_link(s, id, link) do
    here = link_id(link)

    cond do
      known = s.also[id] -> {s, known}
      id == here or is_map_key(s.links, id) or not is_map_key(s.links, here) -> {s, id}
      true -> {also(s, id, here), here}
    end
  end

  defp also(s, id, here),
    do: %{s | also: Map.put(s.also, id, here), others: Map.update(s.others, here, [id], &[id | &1])}

  defp not_also(s, id) do
    {ids, others} = Map.pop(s.others, id, [])
    if ids == [], do: s, else: %{s | others: others, also: Map.drop(s.also, ids)}
  end

  defp link_id(link), do: "#{link["source"]} #{link["relation"]} #{link["target"]}"
  defp after_({s, changes}, moved), do: {s, moved ++ changes}

  @doc """
  Adds what was saved, as `GET /api/boards/NAME/json` of a Graphboard gives it. What is here already is newer, and stays: only what it lacks comes from there.
  """
  def load(s, %{"nodes" => nodes, "edges" => edges}, now \\ 0) do
    with {:ok, s, some} <- each(s, nodes, &load_node(&1, &2, now)),
         {:ok, s, more} <- each(s, edges, &load_link(&1, &2, now)),
         do: {:ok, s, some ++ more}
  end

  defp load_node(s, node, now) do
    old = s.nodes[s.keys[{node["type"], node["key"]}]] || %{}
    given = %{"props" => Map.merge(node["props"] || %{}, old["props"] || %{}), "name" => old["name"] || node["name"]}

    with {:ok, s, changes} <- add_node(s, node |> Map.take(@node) |> Map.delete("id") |> Map.merge(given), & &1, now) do
      {s, _, moved} = same(s, node["id"], node)
      {:ok, s, changes ++ moved}
    end
  end

  defp load_link(s, link, now) do
    with {:ok, source} <- which(s, link["source"]),
         {:ok, target} <- which(s, link["target"]) do
      ends = %{"source" => source, "target" => target}
      there? = is_map_key(s.keys, {source, link["relation"], target})
      added = if there?, do: {:ok, s, []}, else: add_link(s, link |> Map.delete("id") |> Map.merge(ends), & &1, now)
      with {:ok, s, changes} <- added, do: {:ok, s |> same_link(link["id"], Map.merge(link, ends)) |> elem(0), changes}
    end
  end

  @doc """
  Adds things and links, or changes them: `%{"nodes" => [...], "edges" => [...]}`, all of it or none. A thing needs a `type` and a
  `key`, or an `id`; one that is there keeps the properties that are not named. An end of a link is an id or `[type, key]`.
  With `"untrusted" => true` strangers wrote it.
  """
  def add(s, %{} = batch, now \\ 0) do
    mark = &mark(&1, batch)

    with {:ok, s, some} <- each(s, batch["nodes"] || [], &add_node(&1, &2, mark, now)),
         {:ok, s, more} <- each(s, batch["edges"] || [], &add_link(&1, &2, mark, now)),
         do: {:ok, s, some ++ more}
  end

  defp add_node(s, %{} = given, mark, now) do
    id =
      s.also[given["id"]] || given["id"] || s.keys[{given["type"], given["key"]}] || "#{given["type"]}:#{given["key"]}"

    old = s.nodes[id] || %{}

    with true <- is_binary(given["id"]) or (text?(given["type"]) and text?(given["key"])),
         true <- is_map(given["props"] || %{}),
         props = Map.merge(old["props"] || %{}, given["props"] || %{}),
         {:ok, node} <- as_node(old |> Map.merge(given) |> Map.merge(%{"id" => id, "props" => props})) do
      ok(put(s, if(old["untrusted"], do: Map.put(node, "untrusted", true), else: mark.(node)), now))
    else
      false -> {:error, "a thing has a type and a key, or an id, and its props are a map"}
      error -> error
    end
  end

  defp add_node(_, _, _, _), do: {:error, "a thing is a map"}

  defp add_link(s, %{} = given, mark, now) do
    with {:ok, source} <- which(s, given["source"]),
         {:ok, target} <- which(s, given["target"]),
         ends = %{"source" => source, "target" => target},
         id =
           s.also[given["id"]] || given["id"] || s.keys[{source, given["relation"], target}] ||
             link_id(Map.merge(given, ends)),
         {:ok, link} <- as_link(given |> Map.merge(ends) |> Map.put("id", id)),
         do: ok(join(s, mark.(link), now))
  end

  defp add_link(_, _, _, _), do: {:error, "a link is a map"}

  defp which(s, id) when is_binary(id), do: {:ok, s.also[id] || id}

  defp which(s, [type, key]) do
    case s.keys[{type, key}] do
      nil -> {:error, "there is no #{type} #{key}"}
      id -> {:ok, id}
    end
  end

  defp which(_, _), do: {:error, "an end of a link is an id, or [type, key]"}

  @doc "Without the thing or the link that has this id, and without the links of the thing."
  def remove(s, id) do
    id = s.also[id] || id
    if is_map_key(s.links, id), do: unlink(s, id), else: drop(s, [id])
  end

  @doc "Without the things that were not touched since `time`, and the oldest tenth when there are more than it may hold."
  def forget(s, time \\ nil) do
    over = map_size(s.at) - s.most
    count = if over > 0, do: over + div(s.most, 10), else: 0

    case oldest(s.touched, time, count, []) do
      [] ->
        {:ok, s, []}

      ids ->
        {:ok, s, changes} = drop(s, ids)
        {:ok, s, Enum.map(changes, &Map.put(&1, "forgotten", true))}
    end
  end

  defp oldest(set, time, count, ids) do
    with false <- :gb_sets.is_empty(set),
         {{_, at, id}, rest} = :gb_sets.take_smallest(set),
         true <- count > 0 or (time != nil and at < time) do
      oldest(rest, time, count - 1, [id | ids])
    else
      _ -> ids
    end
  end

  defp put(s, %{"id" => id} = node, now) do
    old = s.nodes[id]
    s = touch(s, id, now)

    if old == node do
      {s, []}
    else
      keys = if old, do: without_key(s.keys, old), else: s.keys
      keys = if node["key"], do: Map.put(keys, {node["type"], node["key"]}, id), else: keys
      s = %{s | nodes: Map.put(s.nodes, id, node), keys: keys}
      {s, [change("node", node, old)]}
    end
  end

  defp without_key(keys, %{"id" => id} = node) do
    at = {node["type"], node["key"]}
    if keys[at] == id, do: Map.delete(keys, at), else: keys
  end

  defp join(s, %{"id" => id, "source" => source, "target" => target} = link, now) do
    old = s.links[id]
    s = s |> touch(source, now) |> touch(target, now)

    cond do
      old == link ->
        {s, []}

      old && triple(old) != triple(link) ->
        {:ok, s, gone} = unlink(s, id)
        {s, new} = join(s, link, now)
        {s, gone ++ new}

      true ->
        # by thing, relation and way: which links are there. This is what makes it a graph
        ends =
          Enum.reduce(ends(link), s.ends, fn at, ends -> Map.update(ends, at, MapSet.new([id]), &MapSet.put(&1, id)) end)

        s = %{s | links: Map.put(s.links, id, link), ends: ends, keys: Map.put_new(s.keys, triple(link), id)}
        {s, [change("edge", link, old) |> Map.put("ends", called_ends(s, link))]}
    end
  end

  defp unlink(s, id) do
    case Map.pop(s.links, id) do
      {nil, _} ->
        {:ok, s, []}

      {link, links} ->
        ends = Enum.reduce(ends(link), s.ends, &without_end(&2, &1, id))
        gone = Map.put(removed("edge", link), "ends", called_ends(s, link))
        keys = if s.keys[triple(link)] == id, do: Map.delete(s.keys, triple(link)), else: s.keys
        {:ok, not_also(%{s | links: links, ends: ends, keys: keys}, id), [gone]}
    end
  end

  defp ends(link),
    do:
      [{link["source"], :out}, {link["target"], :in}]
      |> Enum.flat_map(fn {id, way} -> [{id, way}, {id, way, link["relation"]}] end)

  defp without_end(ends, at, id) do
    ids = MapSet.delete(ends[at], id)
    if MapSet.size(ids) == 0, do: Map.delete(ends, at), else: %{ends | at => ids}
  end

  defp drop(s, ids) do
    ids = Enum.filter(ids, &is_map_key(s.at, &1))
    {:ok, s, unlinked} = each(s, ids |> Enum.flat_map(&links(s, &1)) |> Enum.uniq(), &unlink/2)
    nodes = for id <- ids, node = s.nodes[id], do: node

    s = %{
      s
      | nodes: Map.drop(s.nodes, ids),
        keys: Enum.reduce(nodes, s.keys, &without_key(&2, &1)),
        touched: Enum.reduce(ids, s.touched, &:gb_sets.del_element(entry(s.at[&1], &1), &2)),
        at: Map.drop(s.at, ids)
    }

    {:ok, Enum.reduce(ids, s, &not_also(&2, &1)), unlinked ++ Enum.map(nodes, &removed("node", &1))}
  end

  defp touch(s, id, now) do
    touched = if at = s.at[id], do: :gb_sets.del_element(entry(at, id), s.touched), else: s.touched
    n = s.n + 1
    %{s | n: n, at: Map.put(s.at, id, {n, now}), touched: :gb_sets.add_element({n, now, id}, touched)}
  end

  defp entry({n, at}, id), do: {n, at, id}

  defp each(s, items, fun) when is_list(items) do
    Enum.reduce_while(items, {:ok, s, []}, fn item, {:ok, s, all} ->
      case fun.(s, item) do
        {:ok, s, changes} -> {:cont, {:ok, s, [changes | all]}}
        error -> {:halt, error}
      end
    end)
    |> then(&with({:ok, s, all} <- &1, do: {:ok, s, all |> Enum.reverse() |> Enum.concat()}))
  end

  defp each(_, _, _), do: {:error, "`nodes`, `edges` and `changes` are lists"}

  defp ok({s, changes}), do: {:ok, s, changes}
  defp change(what, data, nil), do: %{"op" => "added", "what" => what, "id" => data["id"], "data" => data}

  defp change(what, data, was),
    do: %{"op" => "changed", "what" => what, "id" => data["id"], "data" => data, "was" => was}

  defp removed(what, data), do: %{"op" => "removed", "what" => what, "id" => data["id"], "data" => data}

  @doc false
  # what each end is called, wherever this graph is written down
  def called_ends(s, link) do
    for end_ <- ~w(source target),
        do: with(%{} = node <- s.nodes[link[end_]], do: [node["type"], node["key"] || node["id"]])
  end

  defp triple(link), do: {link["source"], link["relation"], link["target"]}
  defp mark(it, %{"untrusted" => true}), do: Map.put(it, "untrusted", true)
  defp mark(it, _), do: it
  defp text?(t), do: is_binary(t) and t != ""

  defp as_node(%{"type" => type, "id" => id} = given) when is_binary(type) and type != "" and is_binary(id),
    do: {:ok, given |> Map.take(@node) |> read_props(given["props"] || %{})}

  defp as_node(_), do: {:error, "a thing has a type"}

  defp as_link(%{"id" => id, "source" => a, "target" => b, "relation" => relation} = given)
       when is_binary(id) and is_binary(a) and is_binary(b) and is_binary(relation) and relation != "",
       do: {:ok, given |> Map.take(@link) |> read_props(given["props"] || %{})}

  defp as_link(_), do: {:error, "a link has a source, a relation and a target"}

  # what `Cascode.Board.Keep` wrote among the properties is not one
  defp read_props(it, props) do
    it = Map.put(it, "props", Map.drop(props, ~w(_untrusted _waits)))
    if props["_untrusted"] == true, do: Map.put(it, "untrusted", true), else: it
  end

  defp gone?(%{"status" => "retired"}), do: true

  defp gone?(%{"valid_to" => to}) when is_binary(to) do
    case DateTime.from_iso8601(to) do
      {:ok, to, _} -> DateTime.compare(to, DateTime.utc_now()) != :gt
      _ -> false
    end
  end

  defp gone?(_), do: false

  ## Asking

  @doc "The things that a `relation` leads to from these ids, `:out` along it or `:in` against it."
  def along(s, ids, relation, way) do
    end_ = if way == :out, do: "target", else: "source"
    for id <- ids, link <- s.ends[{id, way, relation}] || [], uniq: true, do: s.links[link][end_]
  end

  defp links(s, id), do: for(way <- [:out, :in], link <- s.ends[{id, way}] || [], uniq: true, do: link)

  @doc "The things at most `steps` links away from these ids, whichever way the links go, and the links between them."
  def around(s, ids, steps) do
    seen = ids |> Enum.filter(&is_map_key(s.at, &1)) |> MapSet.new()
    seen = grow(s, seen, seen, steps)

    links =
      for id <- seen, l <- links(s, id), link = s.links[l], uniq: true, do: link

    %{
      "nodes" => for(id <- Enum.sort(seen), node = s.nodes[id], do: node),
      "edges" => links |> Enum.filter(&(&1["source"] in seen and &1["target"] in seen)) |> Enum.sort_by(& &1["id"])
    }
  end

  defp grow(_, seen, _, 0), do: seen

  defp grow(s, seen, edge, steps) do
    next = for id <- edge, l <- links(s, id), end_ <- ~w(source target), into: MapSet.new(), do: s.links[l][end_]
    next = MapSet.difference(next, seen)
    if MapSet.size(next) == 0, do: seen, else: grow(s, MapSet.union(seen, next), next, steps - 1)
  end

  @doc """
  The same as words for a language model: each thing, what it says of itself, and its links. The things that were asked about come first, in
  the order they were asked in. Only whole things are told of, as many as fit in `most` characters; the first is cut if it alone is longer.
  """
  def text(s, ids, steps, most) do
    %{"nodes" => nodes, "edges" => edges} = around(s, ids, steps)
    from = Enum.group_by(edges, & &1["source"])
    place = ids |> Enum.with_index() |> Map.new()

    nodes
    |> Enum.sort_by(&{place[&1["id"]] || map_size(place), &1["id"]})
    |> Enum.reduce_while({[], 0}, fn node, {told, length} ->
      props = for {k, v} <- Enum.sort(node["props"]), do: "\n  #{k}: #{plain(v)}"
      links = for l <- from[node["id"]] || [], do: "\n  #{l["relation"]} -> #{called(s, l["target"])}"
      text = IO.iodata_to_binary(["- ", called(s, node["id"]), props, links])
      length = length + String.length(text) + 1

      cond do
        length <= most + 1 -> {:cont, {[text | told], length}}
        told == [] -> {:halt, {[String.slice(text, 0, most)], length}}
        true -> {:halt, {told, length}}
      end
    end)
    |> then(fn {told, _} -> told |> Enum.reverse() |> Enum.join("\n") end)
  end

  @doc "How many links a thing has."
  def degree(s, id), do: Enum.sum(for way <- [:out, :in], do: MapSet.size(s.ends[{id, way}] || MapSet.new()))

  @doc "What this id is linked to, either way: `{id, spread}`, where the spread is the `weight` of the link, from 0 to 1 (1 when it has none)."
  def beside(s, id) do
    for l <- links(s, id),
        link = s.links[l],
        end_ <- [link["source"], link["target"]],
        end_ != id,
        is_map_key(s.nodes, end_) do
      case link["props"]["weight"] do
        w when is_number(w) -> {end_, w |> max(0) |> min(1)}
        _ -> {end_, 1}
      end
    end
  end

  defp called(s, id) do
    case s.nodes[id] do
      nil -> id
      node -> "#{node["type"]} #{node["name"] || node["key"] || id}"
    end
  end

  defp plain(v) when is_binary(v), do: v
  defp plain(v), do: Cascode.JSON.encode!(v)
end
