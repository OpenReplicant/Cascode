defmodule Cascode.Session do
  @moduledoc """
  A loop in its environment, as a process: events come in from any source, the loop decides on each in turn, and whoever
  subscribes sees what is done about it as it is done. A person's message is one kind of event; it goes to the loop with
  the exchanges before it. Any interface (a web page, a terminal, a voice) is a subscriber, and several may look at one
  session. What is decided goes back as a turn, with the `source` of its event, so a source that acts on its events'
  answers subscribes and takes those that are its own.

  A source is any process that calls `event/3`: `Cascode.Source.Timer` is one; another is started beside the session,
  under the same supervisor, and finds it by name.

      {:ok, session} = Cascode.Session.start_link(loop: [ledger_path: path, tiers: [{Cascode.Tier.System2, opts}]])
      view = Cascode.Session.subscribe(session)
      {:ok, id} = Cascode.Session.say(session, "Which port does the desktop use?")
      receive do
        {Cascode.Session, ^session, {:turn, %{id: ^id, state: :answered, reply: reply}}} -> reply
      end

  It answers while the loop decides, since that is done in a process of its own. What is said meanwhile cuts in: what is
  being worked on is interrupted, and the new message goes next. Other events wait their turn, in order, after the
  person's messages; one sent with `replace: true` takes the place of one from the same source, of the same type and
  subject, that still waits. A decision that crashes is a turn without an answer, and the session goes on.

  The levels decide on an event without its `id` and `time` (`Cascode.Event.input/1`), merged into `:input`; the ledger
  has the rest with the decision. Every decision records the event it was about, a message as type `"message"` from
  `"person"`.

  The ledger holds the conversation, so a session started again on the same file shows it as it was, less what waited to be
  sent; a message it stopped in the middle of is there without an answer. `new/1` begins another, as an entry
  `conversation`.

  Options:

  - `:loop` (required), the options of `Cascode.new/1`, or a function of no arguments that returns them. Give a function
    when they hold a key, or hooks that start a process: it runs in the session, and a supervisor's reports do not show it;
  - `:input`, a map that goes with every message, such as `%{"class" => "quick answer"}` or `%{"private" => false}`;
  - `:ask`, names of tools whose calls wait for a person's yes (`answer/4`), in the ledger as `permission`, and `:wait`, how
    long (ms, default five minutes) until no answer is a no. The time counts in the run's own;
  - `:name`, as `GenServer.start_link/3` takes it.

  A subscriber gets `{Cascode.Session, session, change}`:

  - `{:turn, turn}`: a turn is new or has changed (`Cascode.Session.Turn` says what one holds);
  - `{:asking, calls}`: the calls that wait for a yes, each `%{id, run, tool, arguments}`;
  - `:new`: another conversation has begun, with no turns.
  """
  use GenServer
  alias Cascode.{Event, Ledger}
  alias Cascode.Session.Turn

  @wait 300_000
  @no "the person said no. Do not ask again; go on without it"

  # the last 6 to 11 exchanges go with a message. The oldest go six at a time, so that most messages begin as the one
  # before them did, and the model server has read that already
  @exchanges 6

  def start_link(opts) do
    {name, opts} = Keyword.split(opts, [:name])
    GenServer.start_link(__MODULE__, opts, name)
  end

  @doc "Says something, and returns the number of its turn."
  @spec say(GenServer.server(), String.t()) :: {:ok, integer}
  def say(session, text) when is_binary(text), do: GenServer.call(session, {:say, text})

  @doc """
  An event from a source (`Cascode.Event`: `"type"` and `"source"` at least; what it lacks is filled in), and the number
  of its turn. With `replace: true` it takes the place of a waiting one from the same source, of the same type and
  subject, which ends as interrupted.
  """
  @spec event(GenServer.server(), map, keyword) :: {:ok, integer} | {:error, String.t()}
  def event(session, event, opts \\ []) do
    with {:ok, event} <- Event.check(event), do: GenServer.call(session, {:event, event, opts[:replace] == true})
  end

  @doc "Waits until turn `id` has ended, and returns it; `nil` when there is none, or it was forgotten meanwhile."
  def await(session, id, timeout \\ :infinity), do: GenServer.call(session, {:await, id}, timeout)

  @doc "Interrupts the message being worked on; `:ok` too when there is none."
  def interrupt(session), do: GenServer.call(session, :interrupt)

  @doc "Begins another conversation. The ledger keeps the one before."
  def new(session), do: GenServer.call(session, :new)

  @doc "A person's word on the waiting call `id`. `{:error, :not_waiting}` when none waits under that number."
  def answer(session, id, yes?, note \\ nil), do: GenServer.call(session, {:answer, id, yes?, note})

  @doc "A person's word on how turn `id` was answered, as an outcome of its decision."
  def rate(session, id, good?, note \\ nil), do: GenServer.call(session, {:rate, id, good?, note})

  @doc "How things stand: `%{turns, asking}`, the turns oldest first."
  def view(session), do: GenServer.call(session, :view)

  @doc "As `view/1`; every change after it is sent to the calling process, until it ends."
  def subscribe(session), do: GenServer.call(session, :subscribe)

  @doc "Entry `seq` of the ledger, whole: a step's `id`, a turn's `run` or its `decision`."
  def entry(session, seq), do: GenServer.call(session, {:entry, seq})

  ## The process

  @impl true
  def init(opts) do
    # the ledger and the decision being made are linked to this process; only the second may crash alone
    Process.flag(:trap_exit, true)
    {loop, opts} = Keyword.pop!(opts, :loop)
    loop = if is_function(loop, 0), do: loop.(), else: loop
    hooks = [{:all, self()} | guard(self(), opts[:ask] || [], opts[:wait] || @wait)] ++ Keyword.get(loop, :hooks, [])

    with {:ok, loop} <- Cascode.new(Keyword.put(loop, :hooks, hooks)) do
      :ok = Ledger.follow(loop.ledger)
      # numbers that a page from before a restart does not hold
      first = System.os_time(:millisecond)
      turns = loop.ledger.path |> Ledger.read() |> Turn.restore(first)
      s = %{loop: loop, input: opts[:input] || %{}, turns: turns, next: first + length(turns), events: %{}}
      {:ok, Map.merge(s, %{work: nil, asking: %{}, subscribers: %{}, waiting: []})}
    else
      {:error, reason} -> {:stop, reason}
    end
  end

  defp guard(_session, [], _wait), do: []

  defp guard(session, ask, wait) do
    [
      {"PreToolUse",
       fn event ->
         name = if event["tool"] == "use_tool", do: event["arguments"]["name"], else: event["tool"]
         if name in ask, do: GenServer.call(session, {:ask, event, name, wait}, :infinity), else: :ok
       end}
    ]
  end

  @impl true
  def handle_call({:say, text}, _from, s) do
    s = stop_work(s)
    s = put(%{s | next: s.next + 1, turns: s.turns ++ [Turn.new(s.next, text)]}, s.next, & &1)
    {:reply, {:ok, s.next - 1}, next(s)}
  end

  def handle_call({:event, event, replace?}, _from, s) do
    s = if replace?, do: replace(s, event), else: s
    id = s.next
    turn = Turn.new(id, Event.label(event), event)
    s = put(%{s | next: id + 1, turns: s.turns ++ [turn], events: Map.put(s.events, id, event)}, id, & &1)
    {:reply, {:ok, id}, next(s)}
  end

  def handle_call({:await, id}, from, s) do
    case find(s, id) do
      %{} = turn ->
        if Turn.ended?(turn), do: {:reply, turn, s}, else: {:noreply, %{s | waiting: [{id, from} | s.waiting]}}

      nil ->
        {:reply, nil, s}
    end
  end

  def handle_call(:interrupt, _from, s), do: {:reply, :ok, stop_work(s)}

  def handle_call(:new, _from, s) do
    {:ok, _, _} = Ledger.append(s.loop.ledger, %{"kind" => "conversation"})
    for {_, from} <- s.waiting, do: GenServer.reply(from, nil)
    s = %{stop_work(s) | turns: [], waiting: [], events: %{}}
    {:reply, :ok, tell(s, :new)}
  end

  def handle_call({:rate, id, good?, note}, _from, s) do
    case find(s, id) do
      %{decision: seq} when is_integer(seq) ->
        outcome = %{"result" => if(good?, do: "good", else: "bad"), "source" => "person"}
        {:ok, _} = Cascode.outcome(s.loop, seq, if(note, do: Map.put(outcome, "note", note), else: outcome))
        {:reply, :ok, s}

      _ ->
        {:reply, {:error, :no_such_decision}, s}
    end
  end

  def handle_call({:answer, id, yes?, note}, _from, s) do
    if s.asking[id],
      do: {:reply, :ok, close(s, id, if(yes?, do: :ok, else: {:block, note || @no}), "person")},
      else: {:reply, {:error, :not_waiting}, s}
  end

  def handle_call({:ask, event, tool, wait}, {pid, _} = from, s) do
    id = System.unique_integer([:positive, :monotonic])
    call = %{id: id, run: event["run"], tool: tool, arguments: Turn.cut(event["arguments"])}
    timer = Process.send_after(self(), {:unanswered, id, div(wait, 1000)}, wait)

    {:noreply,
     put_in(s.asking[id], %{call: call, from: from, ref: Process.monitor(pid), timer: timer}) |> tell_asking()}
  end

  def handle_call(:view, _from, s), do: {:reply, show(s), s}

  def handle_call(:subscribe, {pid, _}, s),
    do: {:reply, show(s), put_in(s.subscribers[Process.monitor(pid)], pid)}

  def handle_call({:entry, seq}, _from, s), do: {:reply, Ledger.fetch(s.loop.ledger, seq), s}

  @impl true
  # what comes of a decision, whenever; the rest is about the message being worked on
  def handle_info({Ledger, %{"entry" => %{"kind" => "outcome", "decision" => seq}} = line}, s) do
    turn = Enum.find(s.turns, &(&1.decision == seq))
    {:noreply, if(turn, do: put(s, turn.id, &Turn.see(&1, line)), else: s)}
  end

  def handle_info({Ledger, line}, s), do: {:noreply, at_work(s, &Turn.see(&1, line))}
  def handle_info({:cascode, event}, s), do: {:noreply, at_work(s, &Turn.hear(&1, event))}

  def handle_info({ref, _decision}, %{work: %{ref: ref}} = s) do
    Process.demonitor(ref, [:flush])
    {:noreply, next(%{s | work: nil})}
  end

  def handle_info({:DOWN, ref, _, pid, _}, %{work: %{ref: ref}} = s) do
    Process.unlink(pid)
    receive(do: ({:EXIT, ^pid, _} -> :ok), after: (0 -> :ok))
    {:noreply, s |> at_work(&Turn.fail(&1, "the loop crashed")) |> Map.put(:work, nil) |> next()}
  end

  def handle_info({:DOWN, ref, _, _, _}, s) do
    case Enum.find(s.asking, fn {_, a} -> a.ref == ref end) do
      {id, _} -> {:noreply, close(s, id, {:block, "the run ended first"}, "session")}
      nil -> {:noreply, %{s | subscribers: Map.delete(s.subscribers, ref)}}
    end
  end

  def handle_info({:unanswered, id, seconds}, s) do
    no = {:block, "nobody answered in #{seconds} s"}
    {:noreply, if(s.asking[id], do: close(s, id, no, "session"), else: s)}
  end

  # a decision that crashes is told of by its monitor; without its ledger, or a hook's process, a session is not whole
  def handle_info({:EXIT, pid, reason}, s) do
    if reason == :normal or (s.work && s.work.pid == pid), do: {:noreply, s}, else: {:stop, reason, s}
  end

  def handle_info(_, s), do: {:noreply, s}

  @impl true
  def terminate(_reason, s) do
    if s.work, do: Process.exit(s.work.pid, :kill)
    :ok
  end

  # a report of a crash leaves out what was said, and the keys in the options
  @impl true
  def format_status(status),
    do: Map.new(status, fn {k, v} -> {k, if(k in [:state, :message, :log], do: :left_out, else: v)} end)

  # a person's messages go first. The last thing said is what is wanted; what was said before it and never sent goes along
  # as said. Other events go one by one, in order
  defp next(%{work: nil} = s) do
    waiting = for %{state: :waiting} = t <- s.turns, do: t
    {said, events} = Enum.split_with(waiting, &(&1.source == nil))

    case {Enum.map(said, & &1.id), events} do
      {[], []} ->
        s

      {[], [%{id: id} | _]} ->
        {event, events} = Map.pop!(s.events, id)
        s = put(%{s | events: events}, id, &%{&1 | state: :working, doing: "looking at it"})
        work(s, id, Map.merge(s.input, Event.input(event)), Event.about(event))

      {said, _} ->
        {missed, [id]} = Enum.split(said, -1)
        s = Enum.reduce(missed, s, fn id, s -> put(s, id, &%{&1 | state: :interrupted}) end)
        s = put(s, id, &%{&1 | state: :working, doing: "reading your message"})
        {before, [turn | _]} = Enum.split_while(s.turns, &(&1.id != id))
        input = Map.put(s.input, "text", turn.text)
        input = if before == [], do: input, else: Map.put(input, "earlier", before |> recent() |> Enum.map(&exchange/1))
        work(s, id, input, "message" |> Event.new("person") |> Event.about())
    end
  end

  defp next(s), do: s

  defp work(s, id, input, about) do
    loop = s.loop
    # it has only the decision to give back: what it taught nobody is in the ledger
    task = Task.async(fn -> loop |> Cascode.decide(input, about) |> elem(0) end)
    %{s | work: %{id: id, ref: task.ref, pid: task.pid}}
  end

  # a newer event takes the place of one like it that still waits
  defp replace(s, event) do
    same = &(&1["source"] == event["source"] and &1["type"] == event["type"] and &1["subject"] == event["subject"])

    case Enum.find(s.events, fn {_, e} -> same.(e) end) do
      {id, _} -> put(%{s | events: Map.delete(s.events, id)}, id, &%{&1 | state: :interrupted, why: "replaced"})
      nil -> s
    end
  end

  defp recent(turns), do: Enum.drop(turns, max(div(length(turns), @exchanges) - 1, 0) * @exchanges)

  # the loop has it in its ledger, with what was looked up for it
  defp exchange(%{decision: seq}) when is_integer(seq), do: seq
  defp exchange(t), do: %{"text" => t.text, "reply" => "(no answer: #{t.why || "interrupted"})"}

  # the calls that wait are refused first: their run is stopped, and nobody would hear a later yes
  defp stop_work(%{work: nil} = s), do: s

  defp stop_work(s) do
    s = Enum.reduce(Map.keys(s.asking), s, &close(&2, &1, {:block, "interrupted"}, "session"))
    Cascode.interrupt(s.work.pid)
    s
  end

  defp close(s, id, answer, who) do
    {asked, s} = pop_in(s.asking[id])
    Process.demonitor(asked.ref, [:flush])
    Process.cancel_timer(asked.timer)
    entry = %{"kind" => "permission", "tool" => asked.call.tool, "yes" => answer == :ok, "by" => who}
    entry = with {:block, reason} <- answer, do: Map.put(entry, "reason", reason), else: (:ok -> entry)
    {:ok, _, _} = Ledger.append(s.loop.ledger, Map.put(entry, "run", asked.call.run))
    GenServer.reply(asked.from, answer)
    tell_asking(s)
  end

  defp find(s, id), do: Enum.find(s.turns, &(&1.id == id))
  defp at_work(%{work: nil} = s, _change), do: s
  defp at_work(s, change), do: put(s, s.work.id, change)

  # changes turn `id`, if it is still there, and says so
  defp put(s, id, change) do
    case find(s, id) do
      nil ->
        s

      before ->
        turn = change.(before)
        s = %{s | turns: Enum.map(s.turns, &if(&1.id == id, do: turn, else: &1))}

        {done, waiting} =
          if Turn.ended?(turn), do: Enum.split_with(s.waiting, &(elem(&1, 0) == id)), else: {[], s.waiting}

        for {_, from} <- done, do: GenServer.reply(from, turn)
        s = %{s | waiting: waiting}

        if Map.drop(turn, [:mark]) == Map.drop(before, [:mark]) and turn.state != :waiting,
          do: s,
          else: tell(s, {:turn, turn})
    end
  end

  defp tell_asking(s), do: tell(s, {:asking, show(s).asking})

  defp tell(s, change) do
    for {_, pid} <- s.subscribers, do: send(pid, {__MODULE__, self(), change})
    s
  end

  defp show(s), do: %{turns: s.turns, asking: for({_, a} <- Enum.sort_by(s.asking, &elem(&1, 0)), do: a.call)}
end
