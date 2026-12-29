defmodule Cascode.Source.Graph do
  @moduledoc """
  A source of events that follows a graph's changes, Graphboard's `GET /api/changes`: each change that is wanted goes to
  the session (`:session`, a name or a pid) as an event, so that something appearing in the graph wakes it. It decides
  nothing about a change and asks no model.

      children = [
        {Cascode.Session, name: :assistant, loop: loop},
        {Cascode.Source.Graph, session: :assistant, url: "http://127.0.0.1:8120", key: fn -> File.read!("graph.key") end,
         wants: [%{"what" => "node", "type" => "Discrepancy", "op" => ["added"]}]}
      ]

  `:wants` is a list; a change is wanted when one of them matches it, in every key given: `"what"` (`node`, `edge`,
  `document`), `"op"` (`added`, `changed`, `removed`) and `"type"` (the thing's), each one text or a list of them.

  A wanted change is an event of type `graph.node.added` (its `what` and `op`), with the graph's url as `source`, the
  thing's id as `subject`, the change's time, its cursor as `id`, and as `data` the change's data with its `board`.

  **What the graph says of it** comes along with `:text`, the most characters of it: `data` then has a `text`, the graph's own
  view of the things that the event tells of, so that a decision needs no tool to look them up. It is read as the event
  is made. When that fails the event goes without it, which is logged. Whoever may write to the graph, or sends what is read
  into it, chooses words of it: `:attributes` can name a class (`%{"class" => "graph change"}`) whose recipe has no tool that could
  do harm with them. With `:actions` the text also says what may be done about each thing, for the tool of
  `Cascode.System2.Graphboard.act/1`: the harm that this can do is a proposal that a person says no to.

  **Many at once** are one event, since each event may cost a turn of a language model. A first import writes hundreds,
  often one at a time, so one answer of the graph does not hold them all. After a wanted change the source therefore waits
  until no other has come for `:quiet` ms, but at most `:longest` ms. Up to `:each` changes then go one event each; more
  go as one event of type `graph.changes`, whose `data` has the `count` of all and in `changes` the first `:full` of them,
  each with `type`, `subject` and `data`. The others are only counted: the graph has them.

  **Nothing is lost.** It begins at the end of the stream, or after the cursor `:after`. `:on_cursor` is a function that
  is told each new cursor, for a host to keep: it is never past a wanted change that the session has not taken. While
  the session refuses an event or is not there, the same one is offered again and nothing more is read. When the session
  took an event but was too slow to say so, it gets it twice, with the same `id`. While the graph does not answer, it
  asks again from the same cursor. Each is logged once.

  **What is written with this key** is told as any other change. With `:own` true its data says `own`, by which a `Cascode.Board` that is kept in this same graph
  (`Cascode.Board.Keep`) knows its own words when they come back. Such a board needs a key that nobody else writes with.

  Options, beside `:session`, `:url`, `:wants` and `:name`:

  - `:key`, a function that returns the bearer key, so that no report of a crash holds it;
  - `:after` and `:on_cursor`, as above; `:source`, the events' source, in place of the graph's url;
  - `:text` (default 0: none) and `:actions` (default false), as above;
  - `:attributes`, a map that each event has too, before the session's `:input`: `"class"` picks a recipe for these events alone;
  - `:quiet` (default 2,000 ms: longer than the gap between the writes of an import, short for a person; 0: each answer
    by itself) and `:longest` (default 30,000 ms: an import of minutes is then a few events);
  - `:each` (default 3: a few things are each worth a turn of their own) and `:full` (default 20: enough to see what kind
    of thing happened, and still a small prompt);
  - `:wait` (default 25 s, the most Graphboard allows), how long the graph may hold a request when nothing is new;
  - `:limit` (default 500, at most 5,000), the most changes in one answer;
  - `:pause` (default 200 ms) before asking again after an answer with nothing in it, so that a server that does not wait
    is not asked without end;
  - `:retry` (default 1,000 ms) and `:retry_most` (default 60,000 ms): the wait after a failure, doubled each time up to
    the most.

  Start it after the session, under the same supervisor.
  """
  use GenServer
  require Logger
  alias Cascode.{Event, Session}
  alias Cascode.Now.Graphboard

  @defaults [
    text: 0,
    actions: false,
    own: false,
    attributes: %{},
    quiet: 2_000,
    longest: 30_000,
    each: 3,
    full: 20,
    wait: 25,
    limit: 500,
    pause: 200,
    retry: 1_000,
    retry_most: 60_000
  ]
  # the least each number may be
  @least %{text: 0, quiet: 0, longest: 0, each: 0, full: 0, wait: 0, limit: 1, pause: 1, retry: 1, retry_most: 1}
  @wants ~w(what op type)

  def start_link(opts) do
    {name, opts} = Keyword.split(opts, [:name])
    GenServer.start_link(__MODULE__, opts, name)
  end

  @impl true
  def init(opts) do
    opts = Cascode.Options.validate!(opts, [:session, :url, :wants, :key, :after, :on_cursor, :source] ++ @defaults)
    session = Cascode.Options.fetch!(opts, :session)
    url = opts |> Cascode.Options.fetch!(:url) |> to_string() |> String.trim_trailing("/")
    uri = URI.parse(url)

    (uri.scheme == "http" and uri.host not in [nil, ""]) || raise ArgumentError, ":url must be an http:// url"
    wants?(opts[:wants]) || raise ArgumentError, ":wants must be a list of maps with what, op or type"
    (is_nil(opts[:key]) or is_function(opts[:key], 0)) || raise ArgumentError, ":key must be a function of no arguments"

    for {name, least} <- @least,
        not (is_integer(opts[name]) and opts[name] >= least),
        do: raise(ArgumentError, ":#{name} must be a number of at least #{least}")

    (is_boolean(opts[:actions]) and not (opts[:actions] and opts[:text] == 0)) ||
      raise ArgumentError, ":actions is true or false, and is told in the :text, which must then be more than 0"

    is_boolean(opts[:own]) || raise ArgumentError, ":own is true or false"

    # the source's own say what happened, so none of these may
    (is_map(opts[:attributes]) and
       not Enum.any?(~w(specversion id source type time subject data), &is_map_key(opts[:attributes], &1)) and
       match?({:ok, _}, Event.check(Map.merge(opts[:attributes], %{"type" => "t", "source" => "s"})))) ||
      raise ArgumentError, ":attributes must be a map of names in small letters, without those that an event has"

    opts[:limit] <= 5_000 || raise ArgumentError, ":limit is at most 5000"
    after_ = if opts[:after] != "now", do: opts[:after]

    s = %{
      opts: Map.new(opts),
      session: session,
      source: opts[:source] || URI.to_string(%{uri | userinfo: nil, authority: nil, query: nil, fragment: nil}),
      url: url,
      # where to read next, and what the host was last told
      cursor: after_,
      # who this key is, when `:own` is asked for
      me: nil,
      told: after_,
      # wanted changes that are being gathered, and events that the session has not taken
      held: nil,
      out: [],
      # how long to wait after the last failure; nil while all is well
      graph_wait: nil,
      session_wait: nil
    }

    {:ok, s, {:continue, :go}}
  end

  @impl true
  def handle_continue(:go, s), do: handle_info(:go, s)

  # there is always exactly one :go on its way
  @impl true
  def handle_info(:go, s) do
    {s, ms} =
      cond do
        s.out != [] -> deliver(s)
        s.opts.own and s.me == nil -> who(s)
        s.cursor == nil -> begin(s)
        true -> read(s)
      end

    Process.send_after(self(), :go, ms)
    {:noreply, s}
  end

  def handle_info(_, s), do: {:noreply, s}

  @impl true
  def format_status(status),
    do: Map.new(status, fn {k, v} -> {k, if(k in [:state, :message, :log], do: :left_out, else: v)} end)

  ## The graph

  defp who(s) do
    case Graphboard.me(url: s.url, key: s.opts[:key]) do
      {:ok, me} when is_binary(me) -> {%{up(s) | me: me}, 0}
      {:error, why} when is_binary(why) -> away(s, why)
      _ -> away(s, "it does not say whose key this is")
    end
  end

  # the end of the stream, asked for by itself, so that a host has a cursor before anything happens
  defp begin(s) do
    case ask(s, "now", 0, 0) do
      {:ok, _, cursor} -> {tell(%{up(s) | cursor: cursor}, cursor), 0}
      {:error, why} -> away(s, why)
    end
  end

  defp read(s) do
    case ask(s, s.cursor, s.opts.limit, if(s.held, do: 0, else: s.opts.wait)) do
      {:ok, changes, cursor} -> took(up(s), changes, cursor)
      {:error, why} -> away(s, why)
    end
  end

  # what comes back is checked here, and nothing that goes wrong on the way may show the key or end the process
  defp ask(s, cursor, most, seconds) do
    case Graphboard.read([url: s.url, key: s.opts[:key]], cursor, most, seconds) do
      {:ok, changes, next} when is_list(changes) and is_binary(next) ->
        if Enum.all?(changes, &change?/1),
          do: {:ok, Enum.map(changes, &own(&1, s.me)), next},
          else: {:error, "its answer holds what is not a change"}

      {:error, why} when is_binary(why) ->
        {:error, why}

      _ ->
        {:error, "its answer is not a list of changes"}
    end
  rescue
    e -> {:error, "asking it failed: #{inspect(e.__struct__)}"}
  catch
    _, _ -> {:error, "asking it failed"}
  end

  defp own(%{"by" => me} = change, me) when is_binary(me),
    do: Map.put(change, "data", Map.put(change["data"] || %{}, "own", true))

  defp own(change, _), do: change

  defp change?(%{"cursor" => cursor, "what" => what, "op" => op, "id" => id} = change) do
    Enum.all?([cursor, what, op, id], &(is_binary(&1) and &1 != "")) and
      (is_nil(change["data"]) or is_map(change["data"]))
  end

  defp change?(_), do: false

  # what is held is not kept back for a graph that has gone
  defp away(s, why) do
    if s.graph_wait == nil,
      do: Logger.warning("Cascode.Source.Graph: #{s.source} gives no changes: #{why}. It is asked again")

    ms = longer(s, s.graph_wait)
    s = %{s | graph_wait: ms}
    if s.held, do: {flush(s), 0}, else: {s, ms}
  end

  defp up(%{graph_wait: nil} = s), do: s

  defp up(s) do
    Logger.info("Cascode.Source.Graph: #{s.source} answers again")
    %{s | graph_wait: nil}
  end

  defp longer(s, nil), do: min(s.opts.retry, s.opts.retry_most)
  defp longer(s, ms), do: min(ms * 2, s.opts.retry_most)

  ## Gathering

  defp took(s, changes, cursor) do
    before = s.cursor
    now = time()
    {held, more?} = hold(s, changes, before, now)
    full? = length(changes) >= s.opts.limit
    s = %{s | cursor: cursor, held: held}

    if held do
      # a full answer means there is more to read, so it is not quiet yet
      held = if more? or full?, do: %{held | last: now}, else: held
      gather(tell(%{s | held: held}, held.before), full?, now)
    else
      {tell(s, cursor), if(changes == [], do: s.opts.pause, else: 0)}
    end
  end

  # whether to give what is held now, or how long until the next look
  defp gather(%{held: held, opts: opts} = s, full?, now) do
    left = min(held.last + opts.quiet, held.since + opts.longest) - now

    cond do
      opts.quiet == 0 or now - held.since >= opts.longest -> {flush(s), 0}
      full? -> {s, 0}
      left <= 0 -> {flush(s), 0}
      true -> {s, left}
    end
  end

  # adds the wanted ones: all are counted, and the first few are kept, the newest first
  defp hold(s, changes, before, now) do
    keep = max(s.opts.each, s.opts.full)

    {held, _, more?} =
      Enum.reduce(changes, {s.held, before, false}, fn change, {held, before, more?} ->
        if wanted?(s.opts.wants, change) do
          held = held || %{before: before, since: now, last: now, count: 0, changes: [], to: nil}
          kept = if held.count < keep, do: [change | held.changes], else: held.changes
          {%{held | count: held.count + 1, changes: kept, to: change["cursor"]}, change["cursor"], true}
        else
          {held, change["cursor"], more?}
        end
      end)

    {held, more?}
  end

  defp wanted?(wants, change) do
    has = %{"what" => change["what"], "op" => change["op"], "type" => change["data"]["type"]}
    Enum.any?(wants, fn want -> Enum.all?(want, fn {k, v} -> has[k] in List.wrap(v) end) end)
  end

  defp wants?(wants) do
    is_list(wants) and wants != [] and
      Enum.all?(wants, fn want ->
        is_map(want) and map_size(want) > 0 and
          Enum.all?(want, fn {k, v} -> k in @wants and List.wrap(v) != [] and Enum.all?(List.wrap(v), &is_binary/1) end)
      end)
  end

  ## Events

  # each event with the cursor that holds once the session has taken it
  defp flush(%{held: held} = s) do
    changes = Enum.reverse(held.changes)

    out =
      if held.count <= s.opts.each,
        do: Enum.map(changes, &{one(s, &1), &1["cursor"]}),
        else: [{many(s, held, Enum.take(changes, s.opts.full)), held.to}]

    %{s | held: nil, out: out}
  end

  defp one(s, change) do
    event =
      s.opts.attributes
      |> Map.merge(item(change))
      |> Map.merge(%{"source" => s.source, "id" => change["cursor"]})
      |> Map.update!("data", &Map.merge(&1, text(s, [change])))

    if is_binary(change["at"]), do: Map.put(event, "time", change["at"]), else: event
  end

  defp many(s, held, changes) do
    data = %{"count" => held.count, "changes" => Enum.map(changes, &item/1)}
    more = Map.put(s.opts.attributes, "id", "#{held.before}..#{held.to}")
    Event.new("graph.changes", s.source, Map.merge(data, text(s, changes)), more)
  end

  # nothing that goes wrong here may show the key or keep the event back
  defp text(%{opts: %{text: 0}}, _), do: %{}

  defp text(s, changes) do
    ids = for %{"what" => "node", "op" => op, "id" => id} <- changes, op != "removed", uniq: true, do: id

    with [_ | _] <- ids,
         {:ok, text} when is_binary(text) <- view(s, ids) do
      if text == "", do: %{}, else: %{"text" => String.slice(text, 0, s.opts.text)}
    else
      [] ->
        %{}

      _ ->
        Logger.warning(
          "Cascode.Source.Graph: #{s.source} did not say what it knows of a change; the event goes without"
        )

        %{}
    end
  end

  defp view(s, ids) do
    Graphboard.view([url: s.url, key: s.opts[:key], actions: s.opts.actions], ids, s.opts.text)
  rescue
    _ -> :error
  catch
    _, _ -> :error
  end

  defp item(change) do
    %{
      "type" => "graph.#{change["what"]}.#{change["op"]}",
      "subject" => change["id"],
      "data" => Map.put(change["data"] || %{}, "board", change["board"])
    }
  end

  ## The session

  defp deliver(%{out: [{event, cursor} | rest]} = s) do
    case offer(s.session, event) do
      :ok ->
        if s.session_wait, do: Logger.info("Cascode.Source.Graph: the session takes events again")
        s = %{s | out: rest, session_wait: nil}
        # after the last, all that was read is done with
        {tell(s, if(rest == [], do: s.cursor, else: cursor)), 0}

      {:error, why} ->
        if s.session_wait == nil,
          do: Logger.warning("Cascode.Source.Graph: an event waits: #{why}. It is offered again")

        ms = longer(s, s.session_wait)
        {%{s | session_wait: ms}, ms}
    end
  end

  # the reason of an exit holds the event, so it is not told
  defp offer(session, event) do
    case Session.event(session, event) do
      {:ok, _} -> :ok
      {:error, {_, why}} -> {:error, why}
      error -> error
    end
  catch
    :exit, _ -> {:error, "the session is not there"}
  end

  defp tell(%{told: cursor} = s, cursor), do: s

  defp tell(s, cursor) do
    try do
      if s.opts[:on_cursor], do: s.opts.on_cursor.(cursor)
    catch
      kind, _ -> Logger.warning("Cascode.Source.Graph: :on_cursor failed (#{kind}) for #{cursor}")
    end

    %{s | told: cursor}
  end

  defp time, do: System.monotonic_time(:millisecond)
end
