defmodule Cascode.Board.Keep do
  @moduledoc """
  Writes a `Cascode.Board` to a board of a Graphboard while it runs, and loads it from there at the start.

      children = [
        {Cascode.Session, name: :assistant, loop: loop},
        {Cascode.Board, name: :context, to: :assistant, rules: rules},
        {Cascode.Board.Keep, board: :context, url: url, key: key, into: "context", types: ["Question", "Answer"]},
        {Cascode.Source.Graph, session: :context, url: url, key: key, own: true, wants: [%{"what" => ["node", "edge"]}], quiet: 0, each: 500, limit: 500}
      ]

      Supervisor.start_link(children, strategy: :rest_for_one)

  **The board does not wait for it.** It is a process beside the board that gathers what changed for `:every` ms and sends it as one. While the Graphboard is away it
  asks again, and what waits is one entry for each thing, however often that changed. At the end it sends what is left, once.

  **What is written.** The things of `:types` (all, if not given), and the links between them, under their type and key: one without a key has its id as key. Of a thing that
  changed, only the properties that did. What is removed from the board is retired there, and what the board only forgot stays. What came from a graph is not
  written back. What strangers wrote is `provisional`, and has the property `_untrusted`, by which it is loaded as such.

  **After a restart** the board has again what was changed last, at most as many things as it may hold. No rule tells of that again. A rule with a `for_ms` that was waiting
  for a thing goes on from when it began (the property `_waits`), and tells at once if the time was over meanwhile.

  **Its kinds must be known.** A Graphboard takes only kinds of things and links that it has a word for. What it refuses is dropped, and the kind is logged.

  With a `Cascode.Source.Graph` that follows the same Graphboard, give that `own: true`, and both a key that nobody else writes with; the kept board is then the one to
  follow. Without it an older state of a thing comes back to a board that has a newer one. A thing of another board of that Graphboard that is changed here is written to `:into`, as one there.

  Options, beside `:board`, `:url`, `:key` (a function that returns it), `:into` (a name; made if new) and `:name`: `:types`, `:origin` (`"cascode"`), `:every` (500 ms),
  `:limit` (10,000: the most things that are loaded; give it as the board's `:most`), `:each` (500: the most in one request), `:most` (100,000: the most that wait; what is new beyond that is dropped), and
  `:retry` (1,000 ms), doubled up to `:retry_most` (60,000 ms).
  """
  use GenServer
  require Logger
  alias Cascode.Board
  alias Cascode.Now.Graphboard

  @numbers [every: 500, limit: 10_000, each: 500, most: 100_000, retry: 1_000, retry_most: 60_000]
  # a supervisor gives five seconds to end in
  @last 4_000

  def start_link(opts) do
    {name, opts} = Keyword.split(opts, [:name])
    GenServer.start_link(__MODULE__, opts, name)
  end

  @doc "Sends what waits now: `:ok` when all of it is written, or `{:error, why}`."
  def flush(keep, timeout \\ 60_000), do: GenServer.call(keep, :flush, timeout)

  @impl true
  def init(opts) do
    opts = Cascode.Options.validate!(opts, [:board, :url, :key, :into, :types, origin: "cascode"] ++ @numbers)
    board = Cascode.Options.fetch!(opts, :board)
    url = opts |> Cascode.Options.fetch!(:url) |> to_string() |> String.trim_trailing("/")

    String.starts_with?(url, ["http://", "https://"]) || raise ArgumentError, ":url must be an http:// or https:// url"

    (is_binary(opts[:into]) and opts[:into] != "") ||
      raise ArgumentError, ":into is the name of a board of the Graphboard"

    (is_nil(opts[:key]) or is_function(opts[:key], 0)) || raise ArgumentError, ":key must be a function of no arguments"

    (is_nil(opts[:types]) or (is_list(opts[:types]) and Enum.all?(opts[:types], &is_binary/1))) ||
      raise ArgumentError, ":types is a list of kinds of things"

    for {name, _} <- @numbers,
        not (is_integer(opts[name]) and opts[name] > 0),
        do: raise(ArgumentError, ":#{name} must be a number above 0")

    Process.flag(:trap_exit, true)
    :ok = Board.subscribe(board)

    s = %{
      opts: Map.new(opts),
      graph: [url: url, key: opts[:key]],
      board: board,
      ref: board |> GenServer.whereis() |> Process.monitor(),
      loaded: false,
      # what is to be written, the things by type and key and the links by their ends and relation
      nodes: %{},
      edges: %{},
      # links that came before a thing at their ends, by id
      loose: %{},
      # whether a :go is on its way, and how long the last failure is waited for
      going: true,
      wait: nil,
      full: false
    }

    {:ok, s, {:continue, :go}}
  end

  @impl true
  def handle_continue(:go, s), do: handle_info(:go, s)

  @impl true
  def handle_call(:flush, _from, s) do
    {answer, s} = work(s)
    {:reply, answer, s}
  end

  @impl true
  def handle_info(:go, s), do: {:noreply, %{s | going: false} |> work() |> elem(1)}

  def handle_info({Board, _, changes}, s), do: {:noreply, s |> gather(changes) |> soon()}

  def handle_info({:DOWN, ref, _, _, _}, %{ref: ref} = s), do: {:stop, {:shutdown, :the_board_is_gone}, s}
  def handle_info({:EXIT, _, why}, s), do: {:stop, why, s}
  def handle_info(_, s), do: {:noreply, s}

  @impl true
  def terminate(_, s) do
    # what the board told until now
    s = drain(s)

    if waits?(s) do
      case send_all(s, @last) do
        {:ok, _} -> :ok
        {{:error, why}, s} -> Logger.warning("#{name(s)}: #{count(s)} changes are lost: #{why}")
      end
    end
  end

  defp drain(s) do
    receive do
      {Board, _, changes} -> s |> gather(changes) |> drain()
    after
      0 -> s
    end
  end

  # what is kept and the key stay out of the reports of a crash
  @impl true
  def format_status(status),
    do: Map.new(status, fn {k, v} -> {k, if(k in [:state, :message, :log], do: :left_out, else: v)} end)

  ## In turn: load, then write

  defp work(%{loaded: false} = s) do
    case load(s) do
      {:ok, before} -> work(%{up(s) | loaded: true} |> gather(before))
      {:error, why} -> away(s, why)
    end
  end

  defp work(s) do
    case send_all(s, 30_000) do
      {:ok, s} -> {:ok, up(s)}
      {{:error, why}, s} -> away(s, why)
    end
  end

  # nothing that goes wrong on the way may show the key
  defp load(s) do
    saved =
      case Graphboard.whole(s.graph, s.opts.into, s.opts.limit, s.opts[:types]) do
        {:error, {:status, 404}} -> none(s)
        {:ok, %{"nodes" => nodes, "edges" => edges} = saved} when is_list(nodes) and is_list(edges) -> {:ok, saved}
        {:error, why} -> {:error, why(why)}
        _ -> {:error, "its answer is not a board"}
      end

    with {:ok, saved} <- saved, do: Board.load(s.board, saved)
  rescue
    e -> {:error, "loading failed: #{inspect(e.__struct__)}"}
  end

  # a board that is not there yet is empty; one that is there and cannot be told whole is not
  defp none(s) do
    case Graphboard.boards(s.graph) do
      {:ok, boards} when is_map_key(boards, :erlang.map_get(:into, s.opts)) ->
        {:error, "it cannot give a whole board (`GET /api/boards/NAME/json`): it needs a newer Graphboard"}

      {:ok, _} ->
        {:ok, %{"nodes" => [], "edges" => []}}

      {:error, why} ->
        {:error, why(why)}
    end
  end

  defp away(s, why) do
    if s.wait == nil, do: Logger.warning("#{name(s)}: #{why}. It is tried again")
    ms = min((s.wait || div(s.opts.retry + 1, 2)) * 2, s.opts.retry_most)
    unless s.going, do: Process.send_after(self(), :go, ms)
    {{:error, why}, %{s | wait: ms, going: true}}
  end

  defp up(%{wait: nil} = s), do: %{s | full: false}

  defp up(s) do
    Logger.info("#{name(s)}: it is written again")
    %{s | wait: nil, full: false}
  end

  defp soon(s) do
    if s.going or not waits?(s) do
      s
    else
      Process.send_after(self(), :go, s.opts.every)
      %{s | going: true}
    end
  end

  ## Gathering

  defp gather(s, changes), do: Enum.reduce(changes, s, &one(&2, &1))

  defp one(s, %{"forgotten" => true}), do: s

  defp one(%{loose: loose} = s, %{"what" => "node", "op" => "added", "id" => id, "data" => node} = change)
       when loose != %{} do
    called = [node["type"], node["key"] || id]

    {whole, loose} =
      loose
      |> Map.new(fn {l, %{"data" => link, "ends" => [a, b]} = c} ->
        {l,
         %{c | "ends" => [if(link["source"] == id, do: called, else: a), if(link["target"] == id, do: called, else: b)]}}
      end)
      |> Map.split_with(fn {_, c} -> nil not in c["ends"] end)

    s = one(%{s | loose: %{}}, change)
    Enum.reduce(whole, %{s | loose: loose}, fn {_, c}, s -> one(s, c) end)
  end

  defp one(s, %{"from" => _}), do: s

  defp one(s, %{"what" => "node", "data" => node} = change) do
    props = if was = change["was"], do: other(node["props"], was["props"]), else: node["props"]
    status = if change["op"] == "removed", do: "retired"
    thing(s, node, props, status || status(node))
  end

  defp one(s, %{"what" => "wait", "data" => node, "waits" => waits}), do: thing(s, node, %{"_waits" => waits}, nil)

  defp one(s, %{"what" => "edge", "id" => id, "op" => op, "ends" => ends} = change)
       when (op == "removed" and is_map_key(s.loose, id)) or (op != "removed" and hd(ends) == nil) or
              (op != "removed" and tl(ends) == [nil]) do
    if op != "removed" and map_size(s.loose) < s.opts.most,
      do: put_in(s.loose[id], change),
      else: %{s | loose: Map.delete(s.loose, id)}
  end

  defp one(s, %{"what" => "edge", "data" => link, "ends" => ends} = change) do
    with [source, target] <-
           for({id, called} <- Enum.zip([link["source"], link["target"]], ends), do: end_(s, id, called)),
         true <- source != nil and target != nil do
      put(s, :edges, {source, link["relation"], target}, %{
        "source" => source,
        "relation" => link["relation"],
        "target" => target,
        "props" => marked(link["props"], link),
        "status" => if(change["op"] == "removed", do: "retired", else: status(link))
      })
    else
      _ -> s
    end
  end

  defp one(s, _), do: s

  defp thing(s, node, props, status) do
    key = [node["type"], node["key"] || node["id"]]

    if wanted?(s, node["type"]) do
      old = s.nodes[key] || %{"props" => %{}}

      put(s, :nodes, key, %{
        "type" => hd(key),
        "key" => List.last(key),
        "name" => node["name"] || List.last(key),
        "props" => Map.merge(old["props"], marked(props, node)),
        "status" => status || old["status"] || status(node)
      })
    else
      s
    end
  end

  defp put(s, what, key, item) do
    cond do
      is_map_key(s[what], key) or map_size(s.nodes) + map_size(s.edges) < s.opts.most ->
        %{s | what => Map.put(s[what], key, item)}

      s.full ->
        s

      true ->
        Logger.error("#{name(s)}: #{s.opts.most} changes wait, and new things are not written until it answers")
        %{s | full: true}
    end
  end

  # a thing that a Graphboard named is there under its id, on whichever board; another by its type and key
  defp end_(s, id, called) do
    cond do
      id =~ ~r/\A[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}\z/i -> id
      called == nil -> nil
      wanted?(s, hd(called)) -> called
      true -> nil
    end
  end

  defp wanted?(s, type), do: s.opts[:types] == nil or type in s.opts[:types]
  defp status(it), do: if(it["untrusted"], do: "provisional", else: "confirmed")
  defp marked(props, it), do: if(it["untrusted"], do: Map.put(props, "_untrusted", true), else: props)
  defp other(props, was), do: Map.reject(props, fn {k, v} -> was[k] === v and is_map_key(was, k) end)

  ## Writing

  defp waits?(s), do: s.nodes != %{} or s.edges != %{}
  defp count(s), do: map_size(s.nodes) + map_size(s.edges)

  # the things before the links between them. What is written is no longer waited with, also when the next part fails
  defp send_all(s, ms) do
    parts = for what <- [:nodes, :edges], part <- Enum.chunk_every(s[what], s.opts.each), do: {what, part}

    Enum.reduce_while(parts, {:ok, s}, fn {what, part}, {:ok, s} ->
      case post(s, what, part, ms) do
        :ok -> {:cont, {:ok, %{s | what => Map.drop(s[what], Enum.map(part, &elem(&1, 0)))}}}
        error -> {:halt, {error, s}}
      end
    end)
  end

  # one that is refused keeps all beside it from being written, so it is looked for by halves and left out
  defp post(s, what, part, ms) do
    batch = %{"board" => s.opts.into, "origin" => s.opts.origin, to_string(what) => Enum.map(part, &elem(&1, 1))}

    case Graphboard.add(s.graph, batch, ms) do
      {:ok, answer} ->
        if (n = length(List.wrap(answer["missing"]))) > 0,
          do: Logger.warning("#{name(s)}: links are left out, as #{n} things at their ends are not on #{s.opts.into}")

        :ok

      {:error, {:status, status}} when status in [400, 413, 422] and length(part) > 1 ->
        {one, two} = Enum.split(part, div(length(part), 2))
        with :ok <- post(s, what, one, ms), do: post(s, what, two, ms)

      {:error, {:status, status}} when status in [400, 413, 422] ->
        [{_, it}] = part

        Logger.warning(
          "#{name(s)}: it refused a #{it["type"] || it["relation"]} (#{status}), which is not written. Does it know this kind?"
        )

        :ok

      {:error, why} ->
        {:error, why(why)}
    end
  end

  defp why({:status, status}), do: "it answered #{status}"
  defp why(why) when is_binary(why), do: why
  defp why(_), do: "it does not answer"
  defp name(s), do: "Cascode.Board.Keep (#{s.opts.into})"
end
