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
  `subscribe/1` is sent `{Cascode.Board, board, changes}` for each write. Anyone may ask: `find/2` by a pattern, `around/3`, `text/3` in words for a
  language model, and `edges/1` for a library with the algorithms of graphs.

  **It is thrown away.** Nothing is on disk: after a crash it is empty, and what is worth keeping belongs in Graphboard. Beyond `:most` things
  the oldest tenth is forgotten, and with `:keep_ms` whatever was not touched for so long. No rule tells of what is only forgotten.

  Options, beside `:name`: `:rules` (a map by name), `:to` (a session or a list of them), `:source` (the source of its events; `"board"`), `:most`
  (10,000), `:keep_ms` (none), and `:read`, a function from an event to what `add/2` takes, or `nil` for one to pass over.
  """
  use GenServer
  alias Cascode.Board.{Outbox, Rule, State}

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

  @doc "The caller is sent `{Cascode.Board, board, changes}` for every write, until it ends."
  def subscribe(board), do: GenServer.call(board, :subscribe)

  @doc "Every way a `where` (`Cascode.Board.Rule`) is so now: a list of maps from its names to the things found."
  def find(board, where) do
    if why = Rule.wrong_where(where), do: {:error, why}, else: GenServer.call(board, {:find, where})
  end

  @doc "The things at most `steps` links away from an id or several, and the links between them."
  def around(board, ids, steps \\ 1), do: GenServer.call(board, {:around, List.wrap(ids), steps})

  @doc "The same as text: `:steps` (1), and `:most` characters (4,000)."
  def text(board, ids, opts \\ []),
    do: GenServer.call(board, {:text, List.wrap(ids), opts[:steps] || 1, opts[:most] || 4_000})

  @doc """
  All links as `{source, target, label: relation}`, which `add_edges/2` of [Multigraph](https://hex.pm/packages/multigraph) and libgraph take:

      Multigraph.new(multigraph: true) |> Multigraph.add_edges(Cascode.Board.edges(board)) |> Multigraph.dijkstra(a, b)
  """
  def edges(board), do: GenServer.call(board, :edges)

  @doc "How many things and links there are."
  def size(board), do: GenServer.call(board, :size)

  @impl true
  def init(opts) do
    opts = Keyword.validate!(opts, [:keep_ms, :read, rules: %{}, to: [], source: "board", most: 10_000])
    (is_integer(opts[:most]) and opts[:most] > 0) || raise ArgumentError, ":most is a number above 0"

    (opts[:keep_ms] == nil or (is_integer(opts[:keep_ms]) and opts[:keep_ms] > 0)) ||
      raise ArgumentError, ":keep_ms is a number of ms above 0"

    (opts[:read] == nil or is_function(opts[:read], 1)) || raise ArgumentError, ":read is a function of an event"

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
        State.apply(s.state, event, now())
      end

    case write(s, written) do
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

    {:reply, :ok, %{s | rules: rules, so: so}}
  end

  def handle_call(:subscribe, {pid, _}, s),
    do: {:reply, :ok, %{s | subscribers: Map.put_new_lazy(s.subscribers, pid, fn -> Process.monitor(pid) end)}}

  def handle_call({:find, where}, _from, s),
    do: {:reply, %{"where" => where} |> all(s.state) |> Enum.sort() |> Enum.map(&elem(&1, 1)), s}

  def handle_call({:around, ids, steps}, _from, s), do: {:reply, State.around(s.state, ids, steps), s}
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
  defp write(s, {:ok, state, changes}) do
    s = told(%{s | state: state, n: s.n + 1}, changes)

    if map_size(state.at) > state.most do
      {:ok, state, forgotten} = State.forget(state)
      {:ok, told(%{s | state: state}, forgotten)}
    else
      {:ok, s}
    end
  end

  defp write(_, error), do: error

  defp told(s, []), do: s

  defp told(s, changes) do
    for {pid, _} <- s.subscribers, do: send(pid, {__MODULE__, self(), changes})
    forgotten? = match?([%{"forgotten" => true} | _], changes)

    {so, events} =
      Enum.map_reduce(s.rules, [], fn {name, rule}, events ->
        {so, new} = again(rule, s, s.so[name], changes)
        {{name, so}, [new | events]}
      end)

    events = events |> Enum.reverse() |> Enum.concat()
    if events != [] and not forgotten?, do: Enum.each(s.outboxes, &Outbox.send(&1, events))
    %{s | so: Map.new(so)}
  end

  defp again(rule, s, so, changes) do
    {so, events} =
      rule
      |> Rule.about(s.state, changes)
      |> Enum.reduce({so, []}, fn id, {so, events} ->
        case {so[id], Rule.found(rule, s.state, id)} do
          {nil, nil} -> {so, events}
          {nil, found} -> {Map.put(so, id, found), [Rule.event(rule["give"], found, s.source, id) | events]}
          {found, nil} -> {Map.delete(so, id), over(rule["over"], found, s, id) ++ events}
          {_, _} -> {so, events}
        end
      end)

    {so, Enum.reverse(events)}
  end

  defp over(nil, _, _, _), do: []
  defp over(told, found, s, id), do: [Rule.event(told, found, s.source, id)]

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
