defmodule Cascode.Board do
  @moduledoc """
  A graph in memory that events write and rules watch: what is so now, beside the stream of what happened. It is one process, and
  holds plain maps: the things by id, the links by id, and for each thing which links it has.

      children = [
        {Cascode.Session, name: :assistant, loop: loop},
        {Cascode.Board, name: :context, to: :assistant, rules: rules},
        {Cascode.Source.Graph, session: :context, url: "http://127.0.0.1:8120", key: key, wants: [%{"what" => ["node", "edge"]}],
         quiet: 0, each: 500, limit: 500}
      ]

      Supervisor.start_link(children, strategy: :rest_for_one)

  **In.** It takes events as a session does (`Cascode.Session.event/2`), so any source can be pointed at it. Changes of a Graphboard it knows; for other
  events, `:read` says what is in them. Programs and actors write with `add/2` and `remove/2`.

  **Out.** When something becomes so that a rule (`Cascode.Board.Rule`) describes, its event goes to the sessions of `:to`. Whoever calls
  `subscribe/1` is sent `{Cascode.Board, board, changes}` for each write; a change that came from a graph says `from` which. Anyone may ask: `find/2` by a pattern, `around/3`, `text/3` in words for a
  language model, and `edges/1` for a library with the algorithms of graphs.

  **It is thrown away**, unless `Cascode.Board.Keep` writes it to a Graphboard and loads it again: nothing is on disk, and after a crash it is empty. Beyond `:most` things
  the oldest tenth is forgotten, and with `:keep_ms` whatever was not touched for so long. No rule tells of what is only forgotten.

  **Attention.** With `attention: true` the board also holds how strongly things are lit, by the arithmetic of `Cascode.Now.Activation`: what a write
  changes is lit a little (`:change`), an actor may light more with `light/3`, each passes a part on along its links, shared by the `weight` that the links say,
  and all of it fades with time (`:half_life`). `lit/2` gives the strongest, and `text(board, :lit)` tells a language model of them, strongest first.

  **Traces.** An event of a rule has the `traceparent` ([CloudEvents](https://github.com/cloudevents/spec/blob/main/cloudevents/extensions/distributed-tracing.md))
  of the event that made it so.

  Options, beside `:name`: `:rules` (a map by name), `:to` (a session or a list of them; one that wants only some events is `{session, filter}`, with a `Cascode.Event.Filter`), `:source` (the source of its events; `"board"`), `:most`
  (10,000), `:keep_ms` (none), `:attention` (`true`, or numbers of `Cascode.Now.Activation`), and `:read`, a function from an event to what `add/2` takes, or `nil` for one to pass over.
  """
  use GenServer
  alias Cascode.Event.Filter
  alias Cascode.Board.{Outbox, Rule, State}
  alias Cascode.Now.Activation

  def start_link(opts) do
    {name, opts} = Keyword.split(opts, [:name])
    GenServer.start_link(__MODULE__, opts, name)
  end

  @doc "Adds things and links, or changes them (`Cascode.Board.State.add/3`): `:ok`, or `{:error, why}` and nothing is written."
  def add(board, %{} = batch), do: GenServer.call(board, {:add, batch})

  @doc "Removes a thing with its links, or a link."
  def remove(board, id), do: GenServer.call(board, {:remove, id})

  @doc "Other rules from now on. They tell of what becomes so, not of what is so already; a rule that stays the same goes on."
  def rules(board, rules), do: GenServer.call(board, {:rules, Rule.check!(rules)})

  @doc """
  The caller is sent `{Cascode.Board, board, changes}` for every write, until it ends. A change whose `what` is `wait` says since when rules with a `for_ms`
  wait for a thing (`data`): `waits`, the time by rule.
  """
  def subscribe(board), do: GenServer.call(board, :subscribe)

  @doc "Every way a `where` (`Cascode.Board.Rule`) is so now: a list of maps from its names to the things found."
  def find(board, where) do
    if why = Rule.wrong_where(where), do: {:error, why}, else: GenServer.call(board, {:find, where})
  end

  @doc "The things at most `steps` links away from an id or several, and the links between them."
  def around(board, ids, steps \\ 1), do: GenServer.call(board, {:around, List.wrap(ids), steps})

  @doc "The same as text: `:steps` (1), and `:most` characters (4,000). Of `:lit`, the things that are lit and the links between them."
  def text(board, ids, opts \\ [])
  def text(board, :lit, opts), do: GenServer.call(board, {:text, :lit, 0, opts[:most] || 4_000})

  def text(board, ids, opts),
    do: GenServer.call(board, {:text, List.wrap(ids), opts[:steps] || 1, opts[:most] || 4_000})

  @doc "Lights things, by `strength` above 0 and at most 1, and what they are linked to by a part of it."
  def light(board, ids, strength \\ 0.8) when strength > 0 and strength <= 1,
    do: GenServer.call(board, {:light, List.wrap(ids), strength})

  @doc "The `n` things lit most strongly, as `{id, activation}`."
  def lit(board, n \\ 20), do: GenServer.call(board, {:lit, n})

  @doc """
  All links as `{source, target, label: relation}`, which `add_edges/2` of [Multigraph](https://hex.pm/packages/multigraph) and libgraph take:

      Multigraph.new(multigraph: true) |> Multigraph.add_edges(Cascode.Board.edges(board)) |> Multigraph.dijkstra(a, b)
  """
  def edges(board), do: GenServer.call(board, :edges)

  @doc false
  # what `Cascode.Board.Keep` read: no rule tells of it, and a rule that waited goes on from the time it began. Gives what was here before, as changes
  def load(board, saved), do: GenServer.call(board, {:load, saved}, 60_000)

  @doc "How many things and links there are."
  def size(board), do: GenServer.call(board, :size)

  @impl true
  def init(opts) do
    opts =
      Cascode.Options.validate!(opts, [
        :keep_ms,
        :read,
        attention: false,
        rules: %{},
        to: [],
        source: "board",
        most: 10_000
      ])

    (is_integer(opts[:most]) and opts[:most] > 0) || raise ArgumentError, ":most is a number above 0"

    (opts[:keep_ms] == nil or (is_integer(opts[:keep_ms]) and opts[:keep_ms] > 0)) ||
      raise ArgumentError, ":keep_ms is a number of ms above 0"

    (opts[:read] == nil or is_function(opts[:read], 1)) || raise ArgumentError, ":read is a function of an event"

    for {_, %{} = filter} <- List.wrap(opts[:to]), {:error, why} <- [Filter.check(filter)] do
      raise ArgumentError, "a filter of :to: #{why}"
    end

    outboxes =
      for session <- List.wrap(opts[:to]) do
        {:ok, outbox} = Outbox.start_link(session)
        outbox
      end

    s = %{
      state: State.new(opts[:most]),
      rules: Rule.check!(opts[:rules]),
      # by rule, the things that it is so for, each with what was found
      so: Map.new(opts[:rules], fn {name, _} -> {name, %{}} end),
      # by rule and thing, those that are so but not yet for long enough to be told
      due: %{},
      attention:
        if(opts[:attention], do: Activation.numbers!(if(opts[:attention] == true, do: [], else: opts[:attention]))),
      lit: %{},
      lit_at: now(),
      outboxes: outboxes,
      source: opts[:source],
      read: opts[:read],
      keep_ms: opts[:keep_ms],
      subscribers: %{},
      n: 0
    }

    {:ok, sweep(s)}
  end

  @impl true
  # as a session takes them: see `Cascode.Session.event/3`
  def handle_call({:event, event, _replace?, _how}, _from, s) do
    written =
      if s.read && not String.starts_with?(event["type"], "graph.") do
        case s.read.(event) do
          nil -> {:ok, s.state, []}
          %{} = batch -> State.add(s.state, Map.merge(Map.take(event, ["untrusted"]), batch), now())
        end
      else
        with {:ok, state, changes} <- State.apply(s.state, event, now()),
             do: {:ok, state, from(changes, event["source"] || "graph")}
      end

    case write(s, written, Map.take(event, ["traceparent", "tracestate"])) do
      {:ok, s} -> {:reply, {:ok, s.n}, s}
      error -> {:reply, error, s}
    end
  end

  def handle_call({:add, batch}, _from, s), do: answer(s, State.add(s.state, batch, now()))
  def handle_call({:remove, id}, _from, s), do: answer(s, State.remove(s.state, id))

  def handle_call({:rules, rules}, _from, s) do
    so =
      Map.new(rules, fn {name, rule} ->
        {name, if(s.rules[name] == rule, do: s.so[name], else: all(rule, s.state))}
      end)

    {due, gone} =
      Map.split_with(s.due, fn {{name, _}, _} -> is_map_key(rules, name) and s.rules[name] == rules[name] end)

    s = %{s | rules: rules, so: so, due: due}
    gone |> Map.keys() |> Enum.uniq_by(&elem(&1, 1)) |> Enum.each(&tell_waits(s, elem(&1, 1)))
    {:reply, :ok, s}
  end

  def handle_call({:load, saved}, _from, s) do
    before =
      for {what, all} <- [{"node", s.state.nodes}, {"edge", s.state.links}], {id, it} <- all do
        ends = if what == "edge", do: State.called_ends(s.state, it)
        %{"op" => "added", "what" => what, "id" => id, "data" => it, "ends" => ends}
      end

    case State.load(s.state, saved, now()) do
      {:ok, state, changes} ->
        changes = from(changes, "saved")
        for {pid, _} <- s.subscribers, changes != [], do: send(pid, {__MODULE__, self(), changes})
        s = go_on(%{s | state: state}, saved["nodes"])
        {:ok, s} = if map_size(state.at) > state.most, do: write(s, State.forget(state)), else: {:ok, s}
        ids = s.due |> Map.keys() |> Enum.map(&elem(&1, 1)) |> Enum.uniq()
        {:reply, {:ok, before ++ Enum.flat_map(ids, &waits(s, &1))}, s}

      error ->
        {:reply, error, s}
    end
  end

  def handle_call(:subscribe, {pid, _}, s),
    do: {:reply, :ok, %{s | subscribers: Map.put_new_lazy(s.subscribers, pid, fn -> Process.monitor(pid) end)}}

  def handle_call({:find, where}, _from, s),
    do: {:reply, %{"where" => where} |> all(s.state) |> Enum.sort() |> Enum.map(&elem(&1, 1)), s}

  def handle_call({:around, ids, steps}, _from, s), do: {:reply, State.around(s.state, ids, steps), s}

  def handle_call({:light, _, _}, _from, %{attention: nil} = s),
    do: {:reply, {:error, "this board has no `attention`"}, s}

  def handle_call({:light, ids, strength}, _from, s), do: {:reply, :ok, s |> faded() |> brighter(ids, strength)}

  def handle_call({:lit, n}, _from, s) do
    s = faded(s)
    {:reply, s.lit |> Activation.sorted() |> Enum.take(n) |> Enum.map(&{&1.id, &1.activation}), s}
  end

  def handle_call({:text, :lit, steps, most}, _from, s) do
    s = faded(s)
    {:reply, State.text(s.state, s.lit |> Activation.sorted() |> Enum.map(& &1.id), steps, most), s}
  end

  def handle_call({:text, ids, steps, most}, _from, s), do: {:reply, State.text(s.state, ids, steps, most), s}

  def handle_call(:edges, _from, s),
    do: {:reply, for({_, l} <- s.state.links, do: {l["source"], l["target"], label: l["relation"]}), s}

  def handle_call(:size, _from, s),
    do: {:reply, %{things: map_size(s.state.nodes), links: map_size(s.state.links)}, s}

  @impl true
  def handle_info(:sweep, s) do
    {:ok, s} = write(s, State.forget(s.state, now() - s.keep_ms))
    {:noreply, sweep(s)}
  end

  # it was so for long enough. One that stopped being so, or belongs to a rule that is gone, is no longer waited for
  def handle_info({:due, name, id, ref}, s) do
    case s.due[{name, id}] do
      {^ref, since, trace} ->
        rule = s.rules[name]
        found = rule |> Rule.found(s.state, id) |> lasted(since)
        Enum.each(s.outboxes, &Outbox.send(&1, [Rule.event(rule["give"], found, s.source, id, trace)]))
        s = %{s | due: Map.delete(s.due, {name, id})}
        tell_waits(s, id)
        {:noreply, s}

      _ ->
        {:noreply, s}
    end
  end

  def handle_info({:DOWN, _, _, pid, _}, s), do: {:noreply, %{s | subscribers: Map.delete(s.subscribers, pid)}}
  def handle_info(_, s), do: {:noreply, s}

  # what is in the graph stays out of the reports of a crash
  @impl true
  def format_status(status),
    do: Map.new(status, fn {k, v} -> {k, if(k in [:state, :message, :log], do: :left_out, else: v)} end)

  defp sweep(%{keep_ms: nil} = s), do: s

  defp sweep(s) do
    Process.send_after(self(), :sweep, max(div(s.keep_ms, 4), 10))
    s
  end

  defp answer(s, written) do
    case write(s, written) do
      {:ok, s} -> {:reply, :ok, s}
      error -> {:reply, error, s}
    end
  end

  # what happened is told before room is made, so that nothing is forgotten in the middle of a write
  defp write(s, written, trace \\ %{})

  defp write(s, {:ok, state, changes}, trace) do
    s = %{s | state: state, n: s.n + 1} |> told(changes, trace) |> noticed(changes)

    if map_size(state.at) > state.most do
      {:ok, state, forgotten} = State.forget(state)
      {:ok, told(%{s | state: state}, forgotten, trace)}
    else
      {:ok, s}
    end
  end

  defp write(_, error, _), do: error

  defp told(s, [], _), do: s

  defp told(s, changes, trace) do
    for {pid, _} <- s.subscribers, do: send(pid, {__MODULE__, self(), changes})
    forgotten? = match?([%{"forgotten" => true} | _], changes)

    {s, events} =
      Enum.reduce(s.rules, {s, []}, fn {name, rule}, before ->
        rule
        |> Rule.about(s.state, changes)
        |> Enum.reduce(before, fn id, {s, events} ->
          {s, new} = again(s, name, rule, id, trace, forgotten?)
          {s, new ++ events}
        end)
      end)

    if events != [] and not forgotten?, do: Enum.each(s.outboxes, &Outbox.send(&1, Enum.reverse(events)))
    s
  end

  # what this rule says of this thing now, and what is to be told of it
  defp again(s, name, rule, id, trace, forgotten?) do
    case {s.so[name][id], Rule.found(rule, s.state, id)} do
      {nil, nil} ->
        {s, []}

      {nil, found} ->
        s = put_in(s.so[name][id], found)

        cond do
          forgotten? -> {s, []}
          rule["for_ms"] -> {wait(s, name, id, rule["for_ms"], trace), []}
          true -> {s, [Rule.event(rule["give"], found, s.source, id, trace)]}
        end

      {found, nil} ->
        {waited, due} = Map.pop(s.due, {name, id})
        s = %{s | so: Map.update!(s.so, name, &Map.delete(&1, id)), due: due}

        if waited && not forgotten?, do: tell_waits(s, id)

        case waited do
          nil -> {s, over(rule["over"], found, s, id, trace)}
          {_, since, _} -> {s, over(rule["in_time"], lasted(found, since), s, id, trace)}
        end

      _ ->
        {s, []}
    end
  end

  defp wait(s, name, id, ms, trace) do
    ref = make_ref()
    Process.send_after(self(), {:due, name, id, ref}, ms)
    s = put_in(s.due[{name, id}], {ref, now(), trace})
    tell_waits(s, id)
    s
  end

  defp tell_waits(s, id) do
    if s.subscribers != %{},
      do: for(change <- waits(s, id), {pid, _} <- s.subscribers, do: send(pid, {__MODULE__, self(), [change]}))
  end

  # by the clock on the wall, which goes on while this does not run
  defp waits(s, id) do
    for node <- List.wrap(s.state.nodes[id]) do
      waits =
        for {name, _} <- s.rules, {_, since, _} <- List.wrap(s.due[{name, id}]), into: %{} do
          {name,
           (System.system_time(:millisecond) - now() + since)
           |> DateTime.from_unix!(:millisecond)
           |> DateTime.to_iso8601()}
        end

      %{"op" => "changed", "what" => "wait", "id" => id, "data" => node, "waits" => waits}
    end
  end

  # what is so by what was loaded is not news. Where a rule still waited it goes on waiting, and tells at once if the time is over
  defp go_on(s, nodes) do
    so =
      Map.new(s.rules, fn {name, rule} -> {name, Map.merge(all(rule, s.state), s.so[name], fn _, _, old -> old end)} end)

    # what stopped being so by a link or thing that was loaded
    so =
      Map.new(so, fn {name, found} ->
        {name, Map.filter(found, fn {id, _} -> Rule.found(s.rules[name], s.state, id) end)}
      end)

    due = Map.filter(s.due, fn {{name, id}, _} -> is_map_key(so[name], id) end)
    s = %{s | so: so, due: due}

    for %{"props" => %{"_waits" => %{} = waits}} = node <- nodes,
        id = s.state.keys[{node["type"], node["key"]}],
        {name, since} <- waits,
        ms = s.rules[name]["for_ms"],
        is_map_key(s.so[name], id),
        is_binary(since),
        {:ok, since, _} <- [DateTime.from_iso8601(since)],
        reduce: s do
      s ->
        ref = make_ref()
        gone = max(System.system_time(:millisecond) - DateTime.to_unix(since, :millisecond), 0)
        Process.send_after(self(), {:due, name, id, ref}, max(ms - gone, 0))
        put_in(s.due[{name, id}], {ref, now() - gone, %{}})
    end
  end

  defp from(changes, from), do: Enum.map(changes, &Map.put(&1, "from", from))

  defp lasted(found, since), do: Map.put(found, "so", [%{"props" => %{"ms" => now() - since}}])

  defp over(nil, _, _, _, _), do: []
  defp over(told, found, s, id, trace), do: [Rule.event(told, found, s.source, id, trace)]

  # what a write changed is lit a little: a thing that is new or different, and both ends of a link
  defp noticed(%{attention: nil} = s, _), do: s
  defp noticed(s, []), do: s

  defp noticed(s, changes) do
    ids =
      Enum.flat_map(changes, fn
        %{"op" => "removed"} -> []
        %{"what" => "node", "id" => id} -> [id]
        %{"data" => link} -> [link["source"], link["target"]]
      end)

    s |> faded() |> brighter(ids, s.attention.change)
  end

  defp brighter(s, ids, strength) do
    ids = ids |> Enum.uniq() |> Enum.filter(&is_map_key(s.state.nodes, &1))

    lit =
      ids
      |> Enum.map(&seen(s, &1))
      |> Activation.divided(strength, s.attention)
      |> Enum.flat_map(fn {thing, strength} ->
        # so many links that none would get enough to be lit: they are not walked
        few? = strength / max(State.degree(s.state, thing.id), 1) >= s.attention.floor
        beside = if few?, do: for({id, spread} <- State.beside(s.state, thing.id), do: {seen(s, id), spread}), else: []
        [{thing, strength} | Activation.passed_on(beside, strength)]
      end)

    %{s | lit: Activation.light(s.lit, lit, s.attention)}
  end

  defp seen(s, id) do
    node = s.state.nodes[id]
    %{id: id, name: node["name"] || node["key"] || id, type: node["type"]}
  end

  # to this moment, and without what is no longer there
  defp faded(%{attention: nil} = s), do: s

  defp faded(s) do
    now = now()

    lit =
      s.lit
      |> Map.filter(fn {id, _} -> is_map_key(s.state.nodes, id) end)
      |> Activation.fade(now - s.lit_at, s.attention)

    %{s | lit: lit, lit_at: now}
  end

  defp all(rule, state) do
    type = hd(rule["where"])["type"]

    for {id, node} <- state.nodes,
        type in [nil, node["type"]],
        found = Rule.found(rule, state, id),
        into: %{},
        do: {id, found}
  end

  defp now, do: System.monotonic_time(:millisecond)
end
