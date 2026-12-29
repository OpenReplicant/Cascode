defmodule Cascode.Now.Graphboard do
  @moduledoc """
  Graphboard as the graph behind the picture of now, over its HTTP API. Options, among those of `Cascode.Now`: `:url` and
  `:key` (or a function that returns it, so that no report of a crash holds it). The picture only reads.
  """
  @behaviour Cascode.Now.Graph
  alias Cascode.{HTTP, JSON}

  # a thing with more links than this passes on next to nothing to each, whichever of them these are
  @links 200
  @page 5_000

  @impl true
  def named(opts, text) do
    with {:ok, %{"named" => named}} <- post(opts, "named", %{"text" => String.slice(text, 0, 20_000)}),
         do: {:ok, named |> Enum.map(&thing/1) |> Enum.uniq_by(& &1.id)}
  end

  @impl true
  def links(opts, id) do
    with {:ok, %{"nodes" => nodes, "edges" => edges}} <-
           post(opts, "neighbours", %{"ids" => [id], "hops" => 1, "limit" => @links}) do
      by_id = for n <- nodes, n["status"] != "retired", n["id"] != id, into: %{}, do: {n["id"], thing(n)}

      # the links between the neighbours themselves come along too
      {:ok,
       for %{"source" => a, "target" => b, "spread" => spread} <- edges,
           id in [a, b],
           other = by_id[if(a == id, do: b, else: a)] do
         {other, spread || 0}
       end}
    end
  end

  @impl true
  def things(_opts, []), do: {:ok, []}

  def things(opts, ids) do
    with {:ok, %{"nodes" => nodes}} <- post(opts, "neighbours", %{"ids" => ids, "hops" => 0}),
         do: {:ok, for(n <- nodes, n["status"] != "retired", do: thing(n))}
  end

  @impl true
  def view(opts, id, max) do
    asked = %{"view" => "about", "ids" => List.wrap(id), "max" => max}
    asked = if opts[:actions], do: Map.put(asked, "actions", true), else: asked

    with {:ok, %{"text" => text}} <- post(opts, "view", asked),
         do: {:ok, text}
  end

  # the stream has no name for "now", so its end is found by reading to it
  @impl true
  def changes(opts, nil, _ms), do: last(opts, "0-0")

  def changes(opts, cursor, ms) do
    with {:ok, changes, cursor} <- read(opts, cursor, 500, div(ms, 1000)),
         {:ok, things} <- changed(opts, changes) do
      gone = for %{"what" => "node", "op" => "removed", "id" => id} <- changes, do: {:removed, id}
      {:ok, for(t <- things, do: {:changed, t}) ++ gone, cursor}
    end
  end

  defp last(opts, cursor) do
    case read(opts, cursor, @page, 0) do
      {:ok, [], cursor} -> {:ok, [], cursor}
      {:ok, _, cursor} -> last(opts, cursor)
      error -> error
    end
  end

  # also what `Cascode.Source.Graph` reads the stream with
  @doc false
  def read(opts, cursor, most, seconds) do
    query = URI.encode_query(after: cursor, limit: most, wait: seconds)

    with {:ok, %{"changes" => changes, "cursor" => cursor}} <- ask(opts, "GET", "changes?" <> query, "", seconds),
         do: {:ok, changes, cursor}
  end

  # new words on a thing change it, and so does a link that starts from it
  defp changed(opts, changes) do
    changes = Enum.reject(changes, &(&1["op"] == "removed"))
    {nodes, others} = Enum.split_with(changes, &(&1["what"] == "node"))
    # as it is after the last change; its board is the change's
    nodes = Map.new(nodes, &{&1["id"], Map.merge(&1["data"], %{"id" => &1["id"], "board" => &1["board"]})})
    ids = for %{"data" => d} <- others, id = d["about"] || d["source"], not is_map_key(nodes, id), uniq: true, do: id

    with {:ok, things} <- things(opts, Enum.take(ids, @links)),
         do: {:ok, for({_, n} <- nodes, n["status"] != "retired", do: thing(n)) ++ things}
  end

  @impl true
  def boards(opts) do
    with {:ok, boards} <- ask(opts, "GET", "boards", ""), do: {:ok, Map.new(boards, &{&1["name"], &1["id"]})}
  end

  # these are for `Cascode.Source.Graph` and `Cascode.Board.Keep`
  @doc false
  def me(opts), do: with({:ok, me} <- ask(opts, "GET", "me", ""), do: {:ok, me["id"]})

  @doc false
  # a board as it was written: `{:error, {:status, 404}}` when there is none of that name, or this Graphboard cannot tell it whole
  def whole(opts, board, limit, kinds) do
    query = URI.encode_query([limit: limit] ++ if(kinds, do: [kinds: Enum.join(kinds, ",")], else: []))
    fetch(opts, "GET", "boards/#{URI.encode(board, &URI.char_unreserved?/1)}/json?" <> query, "", 60_000)
  end

  @doc false
  def add(opts, batch, ms \\ 30_000), do: fetch(opts, "POST", "add", JSON.encode!(batch), ms)

  defp thing(n) do
    thing = %{id: n["id"], name: n["name"], type: n["type"], board: n["board"]}
    title = is_map(n["props"]) && n["props"]["title"]
    if is_binary(title), do: Map.put(thing, :title, title), else: thing
  end

  defp post(opts, path, body), do: ask(opts, "POST", path, JSON.encode!(body))

  defp ask(opts, method, path, body, seconds \\ 0) do
    with {:error, {:status, status}} <- fetch(opts, method, path, body, (seconds + 10) * 1000),
         do: {:error, "it answered #{status}"}
  end

  defp fetch(opts, method, path, body, ms) do
    key = if is_function(opts[:key], 0), do: opts[:key].(), else: opts[:key]
    headers = [{"content-type", "application/json"} | if(key, do: [{"authorization", "Bearer #{key}"}], else: [])]

    case HTTP.fetch(method, "#{opts[:url]}/api/#{path}", headers, body, ms) do
      {:ok, 200, body} -> with {:error, _} <- JSON.decode(body), do: {:error, "its answer is not JSON"}
      {:ok, status, _} -> {:error, {:status, status}}
      # what it sent in place of HTTP may hold anything, the key too
      {:error, {:not_http, _}} -> {:error, "its answer is not HTTP"}
      {:error, reason} -> {:error, "no answer: #{inspect(reason)}"}
    end
  end
end
