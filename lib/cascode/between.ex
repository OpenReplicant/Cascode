defmodule Cascode.Between do
  @moduledoc """
  What an agent thinks between two turns of a talk, on the model that it talks with.

  When a reply is out, the model server still holds the whole talk, read and ready, and has nothing to do until somebody speaks. In that time questions are asked over it. An exchange, or a
  silence, meets a condition, and that raises a question (`Cascode.Between.Question`, plain data). The model answers it for itself, after the talk, in a few lines of text. Each answer is an
  event, and so is what comes of it: a note, or something to do. Then what it wrote is dropped from the slot again, so the talk goes on as if nothing had been, but for the
  events. A question is asked over the talk as it
  was when it came up, also when others came in between. Somebody who speaks always comes first: the thought is ended at once, and goes on in the next silence with the answers that it had.

      {:ok, how} = Cascode.Slot.how(url)
      slots = for id <- [0, 1], do: %Cascode.Slot{url: url, how: how, id: id}
      talk = Cascode.Talk.new(how, "You are a friend of the person you talk to. Short sentences.")
      {:ok, between} = Cascode.Between.start_link(slots: slots, talk: talk, questions: "questions.json")
      :ok = Cascode.Between.subscribe(between)                     # {Cascode.Between, between, event}

      {slot, prompt} = Cascode.Between.begin(between, "Good morning!")
      {:ok, reply, size} = Cascode.Slot.stream(slot, prompt, [], "", &(&2 <> &1))
      :ok = Cascode.Between.turn(between, "Good morning!", reply, size)

  **Two slots** (`--parallel 2 --kv-unified`). One has the talk, the other small questions that need nothing of it. When the talk is long (`tidy`) and it is quiet, the questions for what is about
  to go are asked, a shorter talk is read in the other slot, and the two change places. Nobody waits for that.

  **Events**, in the form of `Cascode.Event`, from the source `between`, to who subscribed and to the sessions in `:to`:

  | type | data |
  | --- | --- |
  | `between.answer` | `question`, `as`, `ask`, `answer`: one for each thing asked, as it comes. Of a thought that is ended there may be some and nothing after them |
  | `between.do` | `question`, `do`, `about`, and `asked`, the message that raised it: something it wants to do. Your program, or a session's rules, decide whether it is done |
  | `between.note` | `question`, `note`, `asked`: something to keep. It goes along when the talk is made shorter; to keep it for longer is up to you |
  | `between.shorter` | `was` and `is`, in tokens, and `carried`, the lines that go along |

  What the model wants counts only if it was talked about (`said`) and is not much like something before (`same`): a small model takes things out of its own instructions for things that were
  said. Nothing here acts, and nothing here says whether an answer was good.

  Options: `:slots`, `:talk` and `:questions` (a list or a JSON file); `:to`, sessions, each alone or as `{session, filter}`; `:name`; `:quiet`, a `Cascode.Quiet` that others use as well (else one
  of its own); `:known`, notes from before, beside those in the talk; and the numbers

    * `:tidy` (6,000): from how many tokens on the talk is made shorter; `:stay` (12): how many exchanges stay;
    * `:open` (6): how many questions wait at most, the oldest go first; `:keep` (30): how many lines, of its notes and of what was carried along, go with a talk that is made shorter,
      beside those in `:known`, which all do;
    * `:most` (120): tokens of an answer whose question does not say;
    * `:said` (0.6), `:same` (0.7): how much of it, by its longer words, 0 to 1.
  """
  use GenServer
  require Logger
  alias Cascode.{Event, Quiet, Slot, Talk}
  alias Cascode.Between.Question
  alias Cascode.Board.Outbox
  alias Cascode.Event.Filter

  def start_link(opts) do
    {name, opts} = Keyword.split(opts, [:name])
    GenServer.start_link(__MODULE__, opts, name)
  end

  @doc "Somebody begins to speak: whatever is thought ends now, and the model is free when this returns."
  def heard(between), do: GenServer.call(between, :heard)

  @doc "The message is there: `{slot, prompt}`, to be written with `Cascode.Slot.stream/5`. Does what `heard/1` does. `start` is how the reply begins."
  @spec begin(GenServer.server(), String.t(), String.t()) :: {Slot.t(), String.t()}
  def begin(between, text, start \\ ""), do: GenServer.call(between, {:begin, text, start})

  @doc """
  The reply is out, and it is quiet from now on. `size`: the tokens that the slot holds, as `Cascode.Slot.stream/5` gives them. `more` goes to the conditions of the questions beside `asked` and
  `reply`, and to their words: what your program knows of this exchange, such as `%{"tools" => []}`.
  """
  def turn(between, asked, reply, size, more \\ %{}), do: GenServer.call(between, {:turn, asked, reply, size, more})

  @doc "Nobody goes on after `heard/1`, it was a noise: it is quiet again."
  def nothing(between), do: GenServer.call(between, :nothing)

  @doc "Asks a question by its name in the next silence, whatever its condition. `given` are the words that it may name."
  def ask(between, name, given \\ %{}), do: GenServer.call(between, {:ask, name, given})

  @doc "The talk as it is now (`Cascode.Talk`), and the names of the questions that wait."
  def look(between), do: GenServer.call(between, :look)

  @doc "The caller is sent `{Cascode.Between, between, event}` for each event, until it ends."
  def subscribe(between), do: GenServer.call(between, :subscribe)

  @impl true
  def init(opts) do
    opts =
      Cascode.Options.validate!(
        opts,
        [:slots, :talk, :questions, :quiet] ++
          [to: [], known: [], tidy: 6_000, stay: 12, open: 6, keep: 30, most: 120, said: 0.6, same: 0.7]
      )

    slots =
      case opts[:slots] do
        [%Slot{id: a} = one, %Slot{id: b} = two] when a != b -> {one, two}
        _ -> raise ArgumentError, ":slots are two different slots of one server"
      end

    %Talk{} = opts[:talk] || raise ArgumentError, "the option :talk is needed"
    (is_integer(opts[:stay]) and opts[:stay] > 0) || raise ArgumentError, ":stay is a number above 0"

    outboxes =
      for session <- List.wrap(opts[:to]) do
        with {_, %{} = filter} <- session,
             {:error, why} <- Filter.check(filter),
             do: raise(ArgumentError, "a filter of :to: #{why}")

        {:ok, outbox} = Outbox.start_link(session)
        outbox
      end

    quiet = opts[:quiet] || with({:ok, quiet} <- Quiet.start_link(breath: 0), do: quiet)
    {:ok, tasks} = Task.Supervisor.start_link()

    {:ok,
     %{
       slots: slots,
       talk: opts[:talk],
       questions: Question.load!(Cascode.Options.fetch!(opts, :questions)),
       known: Enum.uniq(opts[:talk].known ++ opts[:known]),
       # what it noted and carried along since
       kept: [],
       numbers: Map.new(Keyword.take(opts, [:tidy, :stay, :open, :keep, :most, :said, :same])),
       quiet: quiet,
       tasks: tasks,
       outboxes: outboxes,
       subscribers: %{},
       # the questions that wait: name, what raised it, the talk as it was then, the answers so far; what is thought now; since when it is quiet, nil while somebody speaks
       open: [],
       thinks: nil,
       still: now(),
       # how often it thought of something by itself in this silence
       mused: 0,
       wanted: [],
       timer: nil
     }}
  end

  @impl true
  def handle_call(:heard, _, s), do: {:reply, :ok, busy(s)}

  def handle_call({:begin, text, start}, _, s) do
    s = busy(s)
    {:reply, {elem(s.slots, 0), Talk.prompt(s.talk, text, start)}, s}
  end

  def handle_call({:turn, asked, reply, size, more}, _, s) do
    s = stop(s)
    data = Map.merge(more, %{"asked" => asked, "reply" => reply})
    talk = Talk.add(s.talk, asked, reply, size)
    new = for {name, q} <- Enum.sort(s.questions), Question.raised?(q, data), do: {name, data, talk, %{}}
    s = %{s | talk: talk, open: Enum.take(s.open ++ new, -s.numbers.open), mused: 0}
    {:reply, :ok, still(s)}
  end

  def handle_call(:nothing, _, s), do: {:reply, :ok, still(s)}

  def handle_call({:ask, name, given}, _, s) do
    if is_map_key(s.questions, name),
      do: {:reply, :ok, next(%{s | open: s.open ++ [{name, given, s.talk, %{}}]})},
      else: {:reply, {:error, "there is no question #{name}"}, s}
  end

  def handle_call(:look, _, s), do: {:reply, {s.talk, Enum.map(s.open, &elem(&1, 0))}, s}

  def handle_call(:subscribe, {pid, _}, s),
    do: {:reply, :ok, %{s | subscribers: Map.put_new_lazy(s.subscribers, pid, fn -> Process.monitor(pid) end)}}

  @impl true
  def handle_info(:look, s), do: {:noreply, next(%{s | timer: nil})}

  def handle_info({:answer, ref, answer, words}, %{thinks: %{ref: ref} = thinks} = s) do
    thinks = %{thinks | done: Map.put(thinks.done, answer["as"], words)}
    {:noreply, tell(%{s | thinks: thinks}, "answer", answer)}
  end

  def handle_info({ref, got}, %{thinks: %{task: %{ref: ref}} = was} = s) do
    Process.demonitor(ref, [:flush])
    {:noreply, %{s | thinks: nil} |> thought(was, got) |> next()}
  end

  def handle_info({:DOWN, ref, _, _, why}, %{thinks: %{task: %{ref: ref}} = was} = s),
    do: {:noreply, %{s | thinks: nil} |> thought(was, {:error, why}) |> next()}

  def handle_info({:DOWN, _, :process, pid, _}, s), do: {:noreply, %{s | subscribers: Map.delete(s.subscribers, pid)}}
  def handle_info(_, s), do: {:noreply, s}

  # a report of a crash would have the talk in it
  @impl true
  def format_status(status),
    do: Map.new(status, fn {k, v} -> {k, if(k in [:state, :message, :log], do: :left_out, else: v)} end)

  ## When

  defp busy(s) do
    s = stop(s)
    :ok = Quiet.busy(s.quiet, true)
    %{s | still: nil}
  end

  defp still(s) do
    :ok = Quiet.busy(s.quiet, false)
    next(%{s | still: now()})
  end

  defp stop(s) do
    if s.timer, do: Process.cancel_timer(s.timer)
    if s.thinks, do: Task.shutdown(s.thinks.task, :brutal_kill)
    # what is answered already is not asked again
    open =
      for {name, given, talk, _} = one <- s.open,
          do: if(s.thinks && s.thinks.one == one, do: {name, given, talk, s.thinks.done}, else: one)

    %{s | timer: nil, thinks: nil, open: open}
  end

  # One thing at a time: what is asked of the last exchanges, then the talk is made shorter, and in a long silence it may think of what it likes
  defp next(%{still: still, thinks: nil} = s) when still != nil do
    if s.timer, do: Process.cancel_timer(s.timer)
    s = %{s | timer: nil}
    quiet = now() - still
    ms = fn name -> round(s.questions[name]["after_seconds"] * 1000) end

    cond do
      one = Enum.find(s.open, fn {name, _, _, _} -> quiet >= ms.(name) end) -> think(s, one)
      s.open != [] -> later(s, s.open |> Enum.map(fn {name, _, _, _} -> ms.(name) end) |> Enum.min() |> Kernel.-(quiet))
      long?(s) -> shorten(s)
      s.talk.turns != [] -> muse(s, quiet, ms)
      true -> s
    end
  end

  defp next(s), do: s

  # each time it takes four times as long, so that a night is not spent with it
  defp muse(s, quiet, ms) do
    case for {name, %{"on" => "silence"}} <- Enum.sort(s.questions), do: {ms.(name) * Integer.pow(4, s.mused), name} do
      [] ->
        s

      some ->
        {at, name} = Enum.min(some)
        if quiet >= at, do: think(%{s | mused: s.mused + 1}, {name, %{}, s.talk, %{}}), else: later(s, at - quiet)
    end
  end

  defp later(s, ms), do: %{s | timer: Process.send_after(self(), :look, max(ms, 1))}

  # a quarter more than what stays, or it would be made shorter after each exchange
  defp long?(s) do
    more = length(s.talk.turns) - s.numbers.stay
    s.talk.size > s.numbers.tidy and more >= max(div(s.numbers.stay, 4), 1)
  end

  ## What

  # Over the talk as it was when the question came up: later on "what is new in that" is answered with what is new now. It is the beginning of what the slot holds, so nothing is read for it
  defp think(s, {name, given, was, done} = one) do
    q = s.questions[name]
    %{slots: slots, talk: talk, quiet: quiet} = s

    start(s, %{one: one, done: done}, fn opts ->
      got = Quiet.run(quiet, fn -> Question.think(slots, was, q, given, [done: done] ++ opts) end)
      # what was thought is dropped from the slot now, and not when somebody waits
      with {:ok, _} <- got, do: Quiet.run(quiet, fn -> Slot.read(elem(slots, 0), Talk.ahead(talk)) end)
      got
    end)
  end

  defp shorten(s) do
    %{slots: slots, talk: talk, quiet: quiet, numbers: %{stay: stay, keep: keep}} = s
    leaving = for {_, %{"on" => "leaving"} = q} <- Enum.sort(s.questions), do: q
    # over what is about to go and nothing else: asked over all of it, the model tells of the newest
    goes = %{talk | turns: Enum.drop(talk.turns, -stay)}

    start(s, %{one: nil, done: %{}}, fn opts ->
      carried =
        for q <- leaving,
            {:ok, %{"card" => card}} <- [
              Quiet.run(quiet, fn -> Question.think(slots, goes, q, %{}, opts) end)
            ],
            line <- Question.carried(q, card),
            do: line

      kept = Enum.take(Enum.uniq(s.kept ++ carried), -keep)
      short = Talk.short(talk, stay, s.known ++ kept)

      with :ok <- Quiet.run(quiet, fn -> Slot.read(elem(slots, 1), Talk.ahead(short)) end),
           do: {:shorter, short, carried, kept}
    end)
  end

  defp start(s, what, fun) do
    {me, ref, most} = {self(), make_ref(), s.numbers.most}
    name = if what.one, do: elem(what.one, 0), else: "leaving"

    told = fn answer, words -> send(me, {:answer, ref, Map.put(answer, "question", name), words}) end

    task = Task.Supervisor.async_nolink(s.tasks, fn -> fun.(told: told, most: most) end)
    %{s | thinks: Map.merge(what, %{task: task, ref: ref})}
  end

  defp thought(s, _, {:shorter, short, carried, kept}) do
    tell(s, "shorter", %{"was" => s.talk.size, "is" => short.size, "carried" => carried})
    {talk, spare} = s.slots
    %{s | talk: short, slots: {spare, talk}, kept: kept}
  end

  defp thought(s, %{one: {name, given, _, _} = one}, {:ok, made}) do
    s = %{s | open: List.delete(s.open, one)}
    heard = Enum.map_join(s.talk.turns, " ", &elem(&1, 0))
    from = %{"question" => name, "asked" => given["asked"]}
    n = s.numbers
    note = Question.note(made, s.questions[name], heard, s.known ++ s.kept, n.same)

    cond do
      note ->
        tell(%{s | kept: Enum.take(s.kept ++ [note], -n.keep)}, "note", Map.put(from, "note", note))

      made["do"] && Question.said(made["about"], s.talk) >= n.said &&
          not Enum.any?(s.wanted, &(Question.alike(&1, made["about"]) >= n.same)) ->
        s = %{s | wanted: Enum.take([made["about"] | s.wanted], 50)}
        tell(s, "do", Map.merge(from, Map.take(made, ["do", "about"])))

      true ->
        s
    end
  end

  # a talk that could not be made shorter stays as it is until there is more of it
  defp thought(s, %{one: one}, wrong) do
    Logger.warning("Cascode.Between: a thought did not come: #{inspect(reason(wrong))}")
    if one, do: %{s | open: List.delete(s.open, one)}, else: %{s | still: nil}
  end

  defp reason({:error, why}) when is_atom(why), do: why
  defp reason({:error, {:status, status}}), do: {:status, status}
  defp reason(_), do: :failed

  defp tell(s, type, data) do
    event = Event.new("between." <> type, "between", data)
    for {pid, _} <- s.subscribers, do: send(pid, {__MODULE__, self(), event})
    Enum.each(s.outboxes, &Outbox.send(&1, [event]))
    s
  end

  defp now, do: System.monotonic_time(:millisecond)
end
