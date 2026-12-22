defmodule Cascode.Now do
  @moduledoc """
  The picture of now: the part of what is known that is active at this moment, shared by everything a loop does. A graph
  holds what is known (`Cascode.Now.Graph`; Graphboard is one); this process holds how strongly a few things of it are
  lit, in memory only, and can lose it.

  On a session, which starts it, tells it of each event and answer, and asks it for each decision:

      Cascode.Session.start_link(loop: loop, now: [url: "http://127.0.0.1:8120", key: fn -> File.read!(path) end])

  or alone:

      {:ok, now} = Cascode.Now.start_link(url: url, key: key)
      :ok = Cascode.Now.event(now, "Is Cascode#44 merged?")
      [%{name: "Cascode#44", type: "PullRequest", activation: 0.8} | _] = Cascode.Now.lit(now, 10)
      {:ok, text} = Cascode.Now.text(now, max: 3000)

  **What lights a thing.** An event that names it, and less strongly an answer of the assistant's that does, or a change of
  it in the graph. What an event lights passes part of it on to what it is linked to, shared among all of that: a thing
  with three links lights all three a little, one with three hundred lights none. An answer and a change light only what
  they name. **What fades it:** each new event (another source's only when it names something, so that a noisy
  source that says nothing about anything known does not wipe out a conversation) and, slowly, time. The numbers and the reasons for them are in
  `Cascode.Now.Activation`.

  **What reads it.** `lit/3` gives the most active. `text/2` gives text for a model's context, of the few that are lit
  strongly enough to be worth its attention, each with its sources. System 2 gets that after the task, where memory's
  text goes (`Cascode.Tier.System2`, `:now`), so the start of the prompt stays as it was and the model server's cache is
  used again; what the conversation holds already is not said twice. What was lit is in the decision's entry in the
  ledger, as `lit`. It is not part of the input, so a level that knows an input again still does.

  **What is private.** There is one picture. As with every other source, all of it counts as private unless it is said
  not to be: a task that is not private is told only of things on the boards named in `:open`, and only their
  names and titles, since the graph's text on a thing may quote what was said of it on another board. That an open thing
  is lit still says that somebody spoke of it, maybe in private: a board that should not tell even that stays out of `:open`.

  **When the graph is away or slow,** the loop goes on without it. No lighting and no text takes longer than `:limit`; one that
  fails is given up, a warning is logged once, and nothing more is asked until the graph's stream of changes answers
  again (looked for every `:retry`). What was lit stays and fades.

  Options: `:url` and `:key` (a function that returns it is best), or `:graph`, another module and its own options;
  `:open` (names of boards, default none); `:links`, how many links out it spreads (0 to 2, default 1); `:told` (default
  `{3, 0.1}`), how many things `text/2` tells of at most, and how active they must be; `:limit` (ms, default 500); `:retry` (ms,
  default 30,000); `:tell`, a process that is sent `{Cascode.Now, pid, things}`, the most active, when they change; `:name`; and the
  numbers of `Cascode.Now.Activation`.
  """
  use GenServer
  require Logger
  alias Cascode.Now.Activation

  @options [graph: Cascode.Now.Graphboard, open: [], links: 1, told: {3, 0.1}, limit: 500, retry: 30_000, tell: nil]
  # what is shown and recorded; the rest is close to going out
  @shown 20
  # the most things of one lighting whose links are looked up, on each step out
  @asked 8
  # what is asked for of one thing; what of it is told depends on the others
  @whole 6_000
  # how long a reader waits for what was sent before it to be taken in
  @patience 2_000
  # how long the graph may hold a question about changes, and how often time alone is counted
  @wait 25_000
  @minute 60_000

  def start_link(opts) do
    {name, opts} = Keyword.split(opts, [:name])
    GenServer.start_link(__MODULE__, opts, name)
  end

  @doc "Something happened: a text, or an event (`Cascode.Event`), of which the subject and every text in its data count."
  @spec event(GenServer.server(), String.t() | map) :: :ok
  def event(now, event), do: GenServer.cast(now, {:event, words(event), person?(event)})

  @doc "The assistant answered."
  @spec answer(GenServer.server(), String.t()) :: :ok
  def answer(now, text) when is_binary(text), do: GenServer.cast(now, {:answer, text})

  @doc """
  The `n` most active things, each with its `:activation`, once the events before this call have been taken in; `[]`
  when that takes longer than 2 s. With `private: false`, only those on boards that are open.
  """
  @spec lit(GenServer.server(), pos_integer, keyword) :: [map]
  def lit(now, n \\ @shown, opts \\ []) do
    now |> look(n, opts) |> elem(0)
  end

  @doc """
  Text on the few most active things, for a model: `{:ok, text}`, empty when there is nothing to say, or `{:error, why}`.
  Options: `:max` characters (default 3000), `:private` (default true) and `:said`, a text that the model has already:
  a thing that it tells of is left out.
  """
  @spec text(GenServer.server(), keyword) :: {:ok, String.t()} | {:error, String.t()}
  def text(now, opts \\ []) do
    case look(now, :told, opts) do
      {[_ | _] = things, %{up: true} = graph} ->
        tell = if opts[:private] == false, do: &names/3, else: &views/3

        with {:error, why} <- within(graph.opts[:limit], fn -> tell.(things, graph, opts) end) do
          GenServer.cast(now, {:away, why})
          {:error, why}
        end

      _ ->
        {:ok, ""}
    end
  end

  @doc "Things as the ledger has them: id, name, type and activation."
  def record(things) do
    for t <- things,
        do: %{"id" => t.id, "name" => t.name, "type" => t.type, "activation" => Float.round(t.activation, 3)}
  end

  @doc "Checks the options, and returns them filled in."
  def options!(opts) do
    {own, rest} = Keyword.split(opts, Keyword.keys(@options))
    {numbers, graph} = Keyword.split(rest, Activation.names())
    opts = Keyword.merge(@options, own) ++ graph
    if opts[:graph] == Cascode.Now.Graphboard, do: graphboard!(graph)
    opts[:links] in 0..2 || raise ArgumentError, ":links is 0, 1 or 2"
    (is_list(opts[:open]) and Enum.all?(opts[:open], &is_binary/1)) || raise ArgumentError, ":open is names of boards"

    for k <- [:limit, :retry],
        not (is_integer(opts[k]) and opts[k] > 0),
        do: raise(ArgumentError, "#{inspect(k)} is a number of ms above 0")

    {opts, Activation.numbers!(numbers)}
  end

  defp graphboard!(graph) do
    unknown = Keyword.keys(graph) -- [:url, :key]
    unknown == [] || raise ArgumentError, "unknown options: #{inspect(unknown)}"

    match?("http://" <> _, graph[:url]) || raise ArgumentError, "the graph needs an http:// :url"
  end

  ## Reading, in the process that asks

  defp look(now, n, opts) do
    GenServer.call(now, {:look, n, opts[:private] != false}, @patience)
  catch
    :exit, _ -> {[], %{up: false}}
  end

  defp views(things, %{module: m, opts: o}, opts) do
    tell(things, opts, fn t ->
      with {:ok, text} <- m.view(o, t.id, @whole), do: {:ok, String.split(text, "\n", trim: true)}
    end)
  end

  defp names(things, %{module: m, opts: o}, opts) do
    with {:ok, known} <- m.things(o, Enum.map(things, & &1.id)) do
      title = Map.new(known, &{&1.id, &1[:title]})
      tell(things, opts, fn t -> {:ok, ["**#{t.name}** (#{t.type})#{if title[t.id], do: ": " <> title[t.id]}"]} end)
    end
  end

  # Each thing has an equal part of the room, and what one leaves goes to those after it, so that a project with a hundred
  # links does not push out the one decision that was asked about. What does not fit is left out by the line, so that every line keeps
  # its source. One whose first line the model has already was told before
  defp tell(things, opts, lines) do
    things
    |> Enum.with_index()
    |> Enum.reduce_while({"", opts[:max] || 3000}, fn {t, i}, {text, left} ->
      case lines.(t) do
        {:ok, []} ->
          {:cont, {text, left}}

        {:ok, [first | _] = lines} ->
          part = if String.contains?(opts[:said] || "", first), do: "", else: fit(lines, div(left, length(things) - i))
          {:cont, {text <> part, left - String.length(part)}}

        error ->
          {:halt, error}
      end
    end)
    |> case do
      {:error, _} = error -> error
      {text, _} -> {:ok, String.trim(text)}
    end
  end

  # the lines that fit, with an empty one after them; nothing when the first, which says what it is about, does not
  defp fit([first | rest], room) do
    room = room - String.length(first) - 2

    {kept, _} =
      Enum.reduce(rest, {[first], room}, fn line, {kept, room} ->
        size = String.length(line) + 1
        if size <= room, do: {[line | kept], room - size}, else: {kept, room}
      end)

    if room < 0, do: "", else: (kept |> Enum.reverse() |> Enum.join("\n")) <> "\n\n"
  end

  # what `fun` returns, or an error: it may crash, and may take `ms`
  defp within(ms, fun) do
    task =
      Task.async(fn ->
        try do
          fun.()
        rescue
          e -> {:error, "it failed: #{inspect(e.__struct__)}"}
        catch
          :throw, {:error, why} -> {:error, why}
          _, _ -> {:error, "it failed"}
        end
      end)

    case Task.yield(task, ms) || Task.shutdown(task, :brutal_kill) do
      {:ok, result} -> result
      _ -> {:error, "no answer within #{ms} ms"}
    end
  end

  defp person?(%{"source" => source}), do: source == "person"
  defp person?(text) when is_binary(text), do: true
  defp person?(_), do: false

  defp words(text) when is_binary(text), do: text
  defp words(event), do: [event["subject"], event["data"]] |> texts() |> Enum.join("\n")

  defp texts(text) when is_binary(text), do: [text]
  defp texts(list) when is_list(list), do: Enum.flat_map(list, &texts/1)
  defp texts(map) when is_map(map), do: map |> Map.values() |> Enum.flat_map(&texts/1)
  defp texts(_), do: []

  ## The process

  @impl true
  def init(opts) do
    Process.flag(:trap_exit, true)
    {opts, set} = options!(opts)
    s = %{opts: opts, set: set, picture: %{}, at: time(), shown: [], up: true, said: false, boards: %{}, stream: nil}
    now = self()
    stream = spawn_link(fn -> stream(now, opts, nil) end)
    Process.send_after(self(), :minute, @minute)
    {:ok, %{s | stream: stream}}
  end

  @impl true
  def handle_cast({:event, text, person?}, s) do
    s = age(s)
    lit = lighting(s, text, s.set.event, s.opts[:links])

    s =
      if person? or match?({:ok, [_ | _]}, lit), do: %{s | picture: Activation.fade(s.picture, :event, s.set)}, else: s

    {:noreply, s |> light(lit) |> show()}
  end

  def handle_cast({:answer, text}, s) do
    s = age(s)
    {:noreply, s |> light(lighting(s, text, s.set.answer, 0)) |> show()}
  end

  def handle_cast({:away, why}, s), do: {:noreply, away(s, why)}

  @impl true
  def handle_call({:look, n, private?}, _from, s) do
    s = age(s)
    things = for t <- Activation.sorted(s.picture), private? or open?(s, t), do: t

    things =
      case n do
        :told ->
          {most, least} = s.opts[:told]
          things |> Enum.take_while(&(&1.activation >= least)) |> Enum.take(most)

        n ->
          Enum.take(things, n)
      end

    {:reply, {things, %{module: s.opts[:graph], opts: s.opts, up: s.up}}, s}
  end

  @impl true
  def handle_info({:stream, {:ok, changes, _}, boards}, s) do
    s = age(%{s | up: true, boards: boards})
    changed = for {:changed, thing} <- changes, do: thing
    removed = for {:removed, id} <- changes, do: id
    s = %{s | picture: Map.drop(s.picture, removed)}
    {:noreply, s |> light(Activation.divided(changed, s.set.change, s.set)) |> show()}
  end

  def handle_info({:stream, {:error, why}, _}, s), do: {:noreply, away(s, why)}

  # so that whoever looks at it sees it fade
  def handle_info(:minute, s) do
    Process.send_after(self(), :minute, @minute)
    {:noreply, s |> age() |> show()}
  end

  def handle_info({:EXIT, pid, reason}, %{stream: pid} = s), do: {:stop, reason, s}
  def handle_info(_, s), do: {:noreply, s}

  @impl true
  def terminate(_reason, s), do: Process.exit(s.stream, :kill)

  # what was talked about, and the key, are not for a report of a crash
  @impl true
  def format_status(status),
    do: Map.new(status, fn {k, v} -> {k, if(k in [:state, :message, :log], do: :left_out, else: v)} end)

  defp open?(s, thing), do: thing[:board] != nil and Enum.any?(s.opts[:open], &(s.boards[&1] == thing.board))

  # what a text lights, `{thing, strength}`; `:none` when the graph is not asked, or did not answer
  defp lighting(%{up: false}, _text, _strength, _links), do: :none

  defp lighting(s, text, strength, links) do
    %{opts: opts, set: set} = s

    within(opts[:limit], fn ->
      with {:ok, named} <- opts[:graph].named(opts, text) do
        lit = Activation.divided(named, strength, set)
        {:ok, lit ++ spread(lit, MapSet.new(named, & &1.id), links, opts, set)}
      end
    end)
  end

  # Each thing is asked for by itself, so that one with very many links does not take the places of the others'. Nothing
  # goes back to what was named, or to a step before
  defp spread(_from, _seen, 0, _opts, _set), do: []

  defp spread(from, seen, links, opts, set) do
    from = for {t, a} <- from, a >= set.floor, do: {t, a}

    next =
      from
      |> Enum.sort_by(fn {t, a} -> {-a, t.name} end)
      |> Enum.take(@asked)
      |> Enum.flat_map(fn {t, a} ->
        case opts[:graph].links(opts, t.id) do
          {:ok, linked} -> Activation.passed_on(linked, a)
          error -> throw(error)
        end
      end)
      |> Enum.reject(fn {t, _} -> t.id in seen end)

    # what came to one thing from several, for the step after
    together = for {_, t} <- Activation.light(%{}, next, set), do: {t, t.activation}
    next ++ spread(together, MapSet.union(seen, MapSet.new(next, fn {t, _} -> t.id end)), links - 1, opts, set)
  end

  defp light(s, {:ok, lit}) do
    if s.said, do: Logger.info("Cascode.Now: the graph answers again")
    light(%{s | said: false}, lit)
  end

  defp light(s, {:error, why}), do: away(s, why)
  defp light(s, :none), do: s
  defp light(s, lit) when is_list(lit), do: %{s | picture: Activation.light(s.picture, lit, s.set)}

  # said once, until a lighting has worked again
  defp away(s, why) do
    if not s.said, do: Logger.warning("Cascode.Now: the loop goes on without the graph: #{why}")
    %{s | up: false, said: true}
  end

  defp age(s) do
    at = time()
    %{s | picture: Activation.fade(s.picture, at - s.at, s.set), at: at}
  end

  defp time, do: System.monotonic_time(:millisecond)

  defp show(s) do
    shown = s.picture |> Activation.sorted() |> Enum.take(@shown)
    if s.opts[:tell] && shown != s.shown, do: send(s.opts[:tell], {__MODULE__, self(), shown})
    %{s | shown: shown}
  end

  ## The graph's changes, in a process that may wait for them

  defp stream(now, opts, cursor) do
    # the names of open boards are looked up each time, and until then nothing is open
    said =
      try do
        with {:ok, boards} <- if(opts[:open] == [], do: {:ok, %{}}, else: opts[:graph].boards(opts)),
             {:ok, changes, cursor} <- opts[:graph].changes(opts, cursor, @wait),
             do: {{:ok, changes, cursor}, boards}
      rescue
        e -> {:error, "it failed: #{inspect(e.__struct__)}"}
      catch
        _, _ -> {:error, "it failed"}
      end

    case said do
      {{:ok, _, cursor} = changes, boards} ->
        send(now, {:stream, changes, boards})
        stream(now, opts, cursor)

      {:error, _} = error ->
        send(now, {:stream, error, %{}})
        Process.sleep(opts[:retry])
        stream(now, opts, cursor)
    end
  end
end
