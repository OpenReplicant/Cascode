defmodule Cascode.Session do
  @moduledoc """
  A loop in its environment, as a process: events come in from any source, the loop decides on each, and whoever
  subscribes sees what is done about it as it is done. A person's message is one kind of event; it goes to the loop with
  the exchanges before it. Any interface (a web page, a terminal, a voice) is a subscriber, and several may look at one
  session; a source that acts on the answers to its events subscribes with a filter (`Cascode.Event.Filter`) and gets
  only those.

  A source is any process that calls `event/3` (`Cascode.Source` names those that are here); another is
  started beside the session, under the same supervisor, and finds it by name.

      {:ok, session} = Cascode.Session.start_link(loop: [ledger_path: path, tiers: [{Cascode.Tier.System2, opts}]])
      view = Cascode.Session.subscribe(session)
      {:ok, id} = Cascode.Session.say(session, "Which port does the desktop use?")
      receive do
        {Cascode.Session, ^session, {:turn, %{id: ^id, state: :answered, reply: reply}}} -> reply
      end

  **The ledger first.** An event is in the ledger (an entry `event`) before `event/3` returns, and its decision names it
  (`"event" => seq`). A session started again on the same file shows the turns as they were; another source's event that
  was not decided waits again, and a message that was stopped in the middle is there without an answer. `new/1` begins
  another conversation, as an entry `conversation`; events that wait are not dropped by it.

  **Two lanes.** The levels before System 2 are quick, so another source's event goes to them at once, beside whatever
  System 2 is doing, in the order the events came; a message goes in its turn. What they cannot answer waits for System 2,
  which takes one thing at a time: a person's messages first, then the events in order. The levels decide on an event
  without its `id` and `time` (`Cascode.Event.input/1`), merged into `:input`. One sent with `replace: true` takes the
  place of one from the same source, of the same type and subject, that has not been started; the ledger says so
  (`dropped`). A decision that crashes is a turn without an answer, and the session goes on.

  **The label.** With System 2's `:labels`, a conversation is private until a person marks it as project work
  (`mark/1`), which only an empty one may be. It is private again from the moment something private comes into it, and
  stays so until `new/1`. No tool and no event marks it.

  **Cutting in** is a setting (`settings/1`, `configure/2`; in the ledger as `settings`, so a person's choice holds over
  `:settings` after a restart):

  - `"interrupt"`: rules, in order, `%{"filter" => filter, "cut_in" => ms | "never"}`. What waits for System 2 while it
    works stops that work after `ms` (0: at once; a later one starts the time again, so what is said in a few messages
    stops it once), if the first rule it matches says so; what matches none waits. Default: a person's message, at once;
  - `"model"`: the model that answers from now on, by the gateway's name for it (`models/1` lists them); `nil`, the one of the description or the recipe.
    A task that may not go to it, since it is private and the model is not local, is answered by that one too;
  - `"messages"`: `"last"` (default), of messages that waited only the last is answered, the others go along with it as
    said; `"each"`, each is answered in turn.

  A message stopped by another with `"last"` ends as interrupted: the new one takes it along. Anything else that was
  stopped goes again after what stopped it: an event in its own turn, a message as a new turn.

  Options:

  - `:loop` (required), the options of `Cascode.new/1`, or a function of no arguments that returns them. Give a function
    when they hold a key, or hooks that start a process: it runs in the session, and a supervisor's reports do not show it;
  - `:input`, a map that goes with every event, such as `%{"class" => "quick answer"}` or `%{"private" => false}`;
  - `:ask`, names of tools whose calls always wait for a person's yes (`answer/4`), in the ledger as `permission`; others wait for one
    when the agent has read text from strangers and the call acts (`Cascode.System2.Guard`). `:wait`, how
    long (ms, default five minutes) until no answer is a no. The time counts in the run's own;
  - `:settings`, as `configure/2` takes them;
  - `:now`, the options of `Cascode.Now`: the session then keeps a picture of now. Every event and every answer of System 2
    lights what it names, System 2 is given text on what is active, and every decision records what was (`lit`). Without
    it there is none;
  - `:exchanges`, how many of the last ones go with a message at the least (default 6; with it up to 11 do, since the oldest are left
    out six at a time);
  - `:limit`, `{count, ms}`: how many events one source may send in that time (default `{60, 60_000}`); more are refused;
  **Off the record.** `off_record/1` starts another session beside this one, for what is not to be kept. Its ledger is in memory only, it has
  none of the loop's hooks (so no memory keeps what is said, and no monitor sees it), every task in it is private, and System 2 has only what reads:
  its files, `recall`, `ledger`, and those of its helpers that work so. It ends with the process that asked for it, and nothing is left of it.
  What the gateway and the model's server keep of a call is theirs to say.

  - `:environment`, a `Cascode.Environment`, which starts a session with it: the session then takes only the events that are
    described there, without what is to be forgotten, and drops those that are too old. `"senses"`, `"rules"` and `"agent"` are then
    settings too, `reset/2` takes back what was set, and `preview/2` says what would be decided;
  - `:name`, as `GenServer.start_link/3` takes it.

  A subscriber gets `{Cascode.Session, session, change}`:

  - `{:turn, turn}`: a turn is new or has changed (`Cascode.Session.Turn` says what one holds);
  - `{:asking, calls}`: the calls that wait for a yes, each `%{id, run, tool, arguments}`, and `untrusted`, from where strangers' text was
    read, when there is any;
  - `{:now, things}`: what is active has changed, the most active first (`Cascode.Now`);
  - `:new`: another conversation has begun.

  One that subscribed with a filter gets only the turns of the events it wants.

  **What came of a decision** is told by whoever saw it (`rate/4`, `outcome/3`). What the session sees by itself it writes
  as soon as the decision is made (`Cascode.Session.Outcome`): how it ended, the time, the tokens. Nothing here learns from
  an outcome. A decision that crashed, or was still being made when the session stopped, is not in the ledger, so nothing
  is written of it; one that was made just before the session was killed may be there without its outcome.
  """
  use GenServer
  alias Cascode.{Environment, Event, Ledger, Now, Trace}
  alias Cascode.Event.Filter
  alias Cascode.Session.{OffRecord, Outcome, Stats, Turn}
  alias Cascode.System2.{Guard, Models, Recipes}

  require Logger

  @wait 300_000
  @no "the person said no. Do not ask again; go on without it"
  @person %{"exact" => %{"source" => "person", "type" => "message"}}
  @settings %{"interrupt" => [%{"filter" => @person, "cut_in" => 0}], "messages" => "last"}
  @limit {60, 60_000}
  # the most ended turns of other sources that are kept to be shown; the ledger has them all
  @kept 100
  # the most entries that `past/2` looks through
  @back 5_000

  # the oldest go so many at a time, so that most messages begin as the one before them did, and the model server has read that
  # already
  @exchanges 6

  def start_link(opts) do
    {name, opts} = Keyword.split(opts, [:name])
    GenServer.start_link(__MODULE__, opts, name)
  end

  @doc "Says something, and returns the number of its turn. An environment without a person takes no messages."
  @spec say(GenServer.server(), String.t()) :: {:ok, integer} | {:error, String.t()}
  def say(session, text) when is_binary(text), do: GenServer.call(session, {:say, text})

  @doc """
  An event from a source (`Cascode.Event`: `"type"` and `"source"` at least; what it lacks is filled in), and the number
  of its turn; `{:error, {:too_many, why}}` past the source's limit. With `replace: true` it takes the place of one from
  the same source, of the same type and subject, that has not been started. A person's message is said, with `say/2`.

  In an environment, `{:error, why}` too for an event that does not fit, and `{:error, {:off, why}}` for a source that is
  off. `posted: true` says that it comes from another program: only a source from `"post"` may send one so.
  """
  @spec event(GenServer.server(), map, keyword) ::
          {:ok, integer} | {:error, String.t() | {:too_many | :off, String.t()}}
  def event(session, event, opts \\ []) do
    with {:ok, event} <- Event.check(event) do
      if event["source"] == "person" and event["type"] == "message",
        do: {:error, "a person's message is said, not sent as an event"},
        else:
          GenServer.call(session, {:event, event, opts[:replace] == true, if(opts[:posted], do: :posted, else: :own)})
    end
  end

  @doc false
  # what came of the action of a decision, by its number: `Cascode.Environment.Actions` tells it
  def acted(session, event, decision), do: GenServer.call(session, {:acted, event, decision})

  @doc "Whether events are taken from `source` now."
  def on?(session, source), do: GenServer.call(session, {:on?, source})

  @doc "The environment it was started with (`Cascode.Environment`), or `nil`."
  def environment(session), do: GenServer.call(session, :environment)

  @doc "How it is doing, in numbers (`Cascode.Session.Stats`)."
  def stats(session), do: GenServer.call(session, :stats)

  @doc """
  What would come of an event, or of a person's message (`%{"type" => "message", "source" => "person", "data" => %{"text" =>
  text}}`), without writing or doing anything, and without counting it: `{:ok, about}`, or `{:error, why}` when it would not
  be taken. `about` has

  - `"event"`, as it would be kept: without what the environment forgets;
  - `"input"`, what of it the levels are given;
  - `"levels"`, what each level says (`Cascode.preview/2`);
  - `"decision"`, the one that would answer, `nil` when none does, or `%{"tier" => "system2", "asked" => false}` when the model
    would be asked, which is not done here;
  - `"action"`, what the environment would then do, as described there;
  - `"off"`, whether the source is off now, so that a real event would be refused.

  The levels are asked in the calling process.
  """
  @spec preview(GenServer.server(), map) :: {:ok, map} | {:error, String.t()}
  def preview(session, event) do
    with {:ok, event} <- Event.check(event),
         {:ok, event, input, loop, off?} <- GenServer.call(session, {:preview, event}) do
      levels = Cascode.preview(loop, input)
      env = environment(session)
      decision = Enum.find(levels, &(&1["action"] != nil or &1["asked"] == false))
      action = env && decision["action"] && Environment.action(env, decision["action"])

      {:ok,
       %{
         "event" => event,
         "input" => input,
         "levels" => levels,
         "decision" => decision,
         "action" => action,
         "off" => off?
       }}
    end
  end

  @doc """
  The last decisions, at most `most`, newest first, as they are in the ledger, each with its `"seq"`. It looks back over the last
  #{@back} entries. They are read in the calling process.
  """
  @spec past(GenServer.server(), pos_integer) :: [map]
  def past(session, most) do
    ledger = loop(session).ledger
    last = Ledger.last(ledger)

    last..max(last - @back, 1)//-1
    |> Stream.map(&{&1, Ledger.fetch(ledger, &1)})
    |> Stream.filter(&match?({_, %{"kind" => "decision", "input" => %{}}}, &1))
    |> Stream.map(fn {seq, entry} -> Map.put(entry, "seq", seq) end)
    |> Enum.take(most)
  end

  @doc false
  # the model as it is set now, with whether a message to it is private
  def system2(session), do: GenServer.call(session, :system2)

  @doc "Waits until turn `id` has ended, and returns it; `nil` when there is none, or it was forgotten meanwhile."
  def await(session, id, timeout \\ :infinity), do: GenServer.call(session, {:await, id}, timeout)

  @doc """
  Interrupts what System 2 is working on; `:ok` too when there is nothing. A voice says with `heard` how much of the reply was heard: that
  much stands as said, and the next message goes with what was not (`Cascode.interrupt/2`).
  """
  def interrupt(session, heard \\ nil), do: GenServer.call(session, {:interrupt, heard})

  @doc """
  Gives what System 2 is working on one more message (`Cascode.add/2`); `{:error, why}` when it works on nothing. One that comes as the
  work ends may go unread: what must have an answer is said (`say/2`).
  """
  def add(session, text) when is_binary(text), do: GenServer.call(session, {:run, {:add, text}})

  @doc "Holds what System 2 is working on (`Cascode.hold/1`), and lets it go on."
  def hold(session), do: GenServer.call(session, {:run, :hold})
  def go_on(session), do: GenServer.call(session, {:run, :go_on})

  @doc "Begins another conversation. The ledger keeps the one before."
  def new(session), do: GenServer.call(session, :new)

  @doc """
  Marks the conversation as project work (`:open`): what a person calls, never a model. `{:error, :private}` once it holds
  a message, since that one was private; `{:error, :no_labels}` when System 2 has no `:labels`.
  """
  def mark(session), do: GenServer.call(session, :mark)

  @doc "The conversation's label, `:private` or `:open`."
  def label(session), do: GenServer.call(session, :label)

  @doc "The label when System 2 has `:labels`, else `nil`: there is nothing to show or mark."
  def marking(session), do: GenServer.call(session, :marking)

  @doc "A person's word on the waiting call `id`. `{:error, :not_waiting}` when none waits under that number."
  def answer(session, id, yes?, note \\ nil), do: GenServer.call(session, {:answer, id, yes?, note})

  @doc "A person's word on how turn `id` was answered, as an outcome of its decision."
  def rate(session, id, good?, note \\ nil), do: GenServer.call(session, {:rate, id, good?, note})

  @doc """
  Says what the right answer to decision `seq` was, `%{"action" => a, "confidence" => c}`: the levels that learn from `source` have it from the next event on
  (`Cascode.teach/5`), and after a restart. `{:error, why}` when there is no such decision.
  """
  def teach(session, seq, %{"action" => a} = answer, source \\ "person") when is_integer(seq) and is_binary(a),
    do: GenServer.call(session, {:teach, seq, answer, source})

  @doc """
  What came of a decision, from whoever saw it: the environment, a monitor, a look-back, a person. `about` names the
  decision, `%{"decision" => seq}`, or the event it was about, `%{"event" => id, "source" => source}` (the event's own
  `id` and `source`; the latest such event, and its latest decision). `outcome` names who reports it, `"source"`, and
  holds anything else, at most 4096 bytes as JSON; a `"result"`, when there is one, is `"good"` or `"bad"`. The source
  `"person"` is a person's word, which no other replaces, and `"session"` is kept for the session's own. No level reads it
  while deciding. `{:ok, seq}`, the decision's number; `{:error, {:missing, why}}` when there is no such decision
  yet; `{:error, why}` for an outcome that is not well formed.
  """
  @spec outcome(GenServer.server(), map, map) :: {:ok, pos_integer} | {:error, String.t() | {:missing, String.t()}}
  def outcome(session, about, outcome) do
    with :ok <- check_outcome(outcome), do: GenServer.call(session, {:outcome, about, outcome})
  end

  defp check_outcome(%{"source" => source} = outcome) when is_binary(source) and source != "" do
    cond do
      source == "session" -> {:error, ~s(the source "session" is the session's own)}
      outcome["result"] not in [nil, "good", "bad"] -> {:error, ~s(a "result" is "good" or "bad")}
      byte_size(JSON.encode!(outcome)) > 4096 -> {:error, "an outcome is at most 4096 bytes as JSON"}
      true -> :ok
    end
  end

  defp check_outcome(_), do: {:error, ~s(an outcome is an object that names its "source")}

  @doc """
  The models that its gateway has, as `[%{"id", "local", "may", "does", "free"}]`: whether it is of this machine, whether what is said now may go to it,
  whether it chats or only decides (`"chat"`, `"decide"`), and whether it is known to cost nothing.
  The gateway is asked in the calling process. `{:error, why}` when it does not answer, or there is no System 2.
  """
  @spec models(GenServer.server()) :: {:ok, [map]} | {:error, String.t()}
  def models(session) do
    case system2(session) do
      {nil, _} -> {:error, "there is no model here"}
      {opts, private} -> Models.list(opts, private)
    end
  end

  @doc """
  Starts a session that keeps nothing (see "Off the record"), which ends with the calling process, or with `GenServer.stop/1`.
  """
  @spec off_record(GenServer.server()) :: {:ok, pid} | {:error, term}
  def off_record(session) do
    with {:ok, opts} <- GenServer.call(session, :start),
         do: GenServer.start(__MODULE__, Keyword.put(opts, :off_record, self()))
  end

  @doc "Whether this is a session that keeps nothing."
  def off_record?(session), do: GenServer.call(session, :off_record?)

  @doc "The process that keeps its picture of now (`Cascode.Now`), or `nil`."
  def now(session), do: GenServer.call(session, :now)

  @doc "How things stand: `%{turns, asking, now}`, the turns oldest first; `now` is what is active, `nil` without a picture of now."
  def view(session), do: GenServer.call(session, :view)

  @doc """
  As `view/1`; every change after it is sent to the calling process, until it ends. With a filter, only the turns of the
  events it wants, and no other change.
  """
  def subscribe(session, filter \\ nil) do
    with {:ok, filter} <- if(filter, do: Filter.check(filter), else: {:ok, nil}),
         do: GenServer.call(session, {:subscribe, filter})
  end

  @doc "Entry `seq` of the ledger, whole: a step's `id`, a turn's `run` or its `decision`."
  def entry(session, seq), do: GenServer.call(session, {:entry, seq})

  @doc """
  The loop it runs, for what the calling process does beside it on the same ledger, such as `Cascode.Decision.Check.run/2`,
  which would hold up the session here. It holds the loop's keys.
  """
  def loop(session), do: GenServer.call(session, :loop)

  @doc "How it cuts in, as `configure/2` takes it."
  def settings(session), do: GenServer.call(session, :settings)

  @doc """
  Changes how it cuts in (`\"interrupt\"`, `\"messages\"`), and in an environment also `\"senses\"`, `\"rules\"` and `\"agent\"`
  (`Cascode.Environment.check_settings/2`); what is left out stays, of one source or helper too. Returns all of it.
  """
  def configure(session, settings), do: GenServer.call(session, {:configure, settings})

  @doc "Takes back what was set while it ran, all of it or the settings named, to what `:settings` and the environment say."
  def reset(session, names \\ nil), do: GenServer.call(session, {:reset, names})

  @doc "What was set while it ran, and still holds: the names of the settings, in a map as `configure/2` took them."
  def chosen(session), do: GenServer.call(session, :chosen)

  @doc "The settings, filled in from the defaults, or why they are not right."
  def check_settings(settings, now \\ @settings)

  def check_settings(%{} = settings, now) do
    all = Map.merge(now, Map.take(settings, ~w(interrupt messages model)))

    cond do
      Map.keys(settings) -- ~w(interrupt messages model) != [] -> {:error, "settings are interrupt, messages and model"}
      not model?(all["model"]) -> {:error, "model is the gateway's name for one, or null"}
      all["messages"] not in ~w(last each) -> {:error, "messages is last or each"}
      not is_list(all["interrupt"]) -> {:error, "interrupt is a list of rules"}
      why = Enum.find_value(all["interrupt"], &rule_why/1) -> {:error, why}
      true -> {:ok, all}
    end
  end

  def check_settings(_, _), do: {:error, "settings are a JSON object"}

  defp model?(nil), do: true
  defp model?(name), do: is_binary(name) and name =~ ~r/\A[!-~]{1,200}\z/

  defp rule_why(%{"filter" => filter, "cut_in" => cut_in} = rule) when map_size(rule) == 2 do
    case Filter.check(filter) do
      {:error, why} -> why
      {:ok, _} when cut_in == "never" or (is_integer(cut_in) and cut_in in 0..600_000) -> nil
      {:ok, _} -> "cut_in is a number of ms up to 600000, or never"
    end
  end

  defp rule_why(_), do: "a rule is {filter, cut_in}"

  ## The process

  @impl true
  def init(opts) do
    # the ledger and the decisions being made are linked to this process; only the second may crash alone
    Process.flag(:trap_exit, true)
    start = opts
    {loop, opts} = {Cascode.Options.fetch!(opts, :loop), Keyword.delete(opts, :loop)}
    exchanges = opts[:exchanges] || @exchanges
    (is_integer(exchanges) and exchanges > 0) || raise ArgumentError, ":exchanges is a whole number above 0"
    loop = if is_function(loop, 0), do: loop.(), else: loop
    # it goes when whoever asked for it does
    owner = opts[:off_record] && Process.monitor(opts[:off_record])
    {loop, opts} = if owner, do: OffRecord.options(loop, opts), else: {loop, opts}
    watcher = {:all, self()}
    hooks = [watcher | guard(self(), opts[:ask] || [], opts[:wait] || @wait)] ++ Keyword.get(loop, :hooks, [])

    tiers = loop |> Keyword.get(:tiers, []) |> ask_person(self(), opts[:ask] || [], opts[:wait] || @wait)
    loop = Keyword.put(loop, :tiers, tiers)
    loop = if opts[:now], do: Keyword.put(loop, :tiers, tell_now(tiers, self())), else: loop

    env = opts[:environment] && Environment.open(opts[:environment], Cascode.Options.fetch!(loop, :ledger_path))

    with {:ok, settings} <-
           check_settings(if(env, do: Map.take(env.settings, ~w(interrupt messages)), else: opts[:settings] || %{})),
         {:ok, now} <- start_now(opts[:now]),
         {:ok, loop} <- Cascode.new(Keyword.put(loop, :hooks, hooks)) do
      :ok = Ledger.follow(loop.ledger)
      lines = Ledger.read(loop.ledger.path)
      # numbers that a page from before a restart does not hold
      first = System.os_time(:millisecond)
      turns = Turn.restore(lines, first)
      stored = for %{"seq" => seq, "entry" => %{"kind" => "event", "event" => e}} <- lines, into: %{}, do: {seq, e}
      said = for %{"entry" => %{"kind" => "settings", "settings" => set}} <- lines, do: set

      base = if env, do: Map.merge(settings, env.settings), else: settings
      chosen = still(List.last(said) || opts[:chosen] || %{}, env)

      s = %{
        start: start,
        owner: owner,
        environment: env,
        loop: loop,
        # System 2 as the description has it
        agent: env && Enum.find_value(loop.tiers, fn {m, state} -> m == Cascode.Tier.System2 && state end),
        lanes: lanes(loop, watcher),
        input: opts[:input] || %{},
        now: now,
        lit: if(now, do: []),
        # how System 2 takes an input that does not say whether it is private
        unmarked: Enum.find_value(tiers, :private, fn {m, o} -> m == Cascode.Tier.System2 && o[:unmarked] end),
        labels: Enum.any?(tiers, fn {m, o} -> m == Cascode.Tier.System2 && o[:labels] == true end),
        label: restore_label(lines),
        opts: Keyword.take(opts, [:now]),
        turns: turns,
        next: first + length(turns),
        # what it was started with, what was set since, and the two together
        base: base,
        chosen: chosen,
        settings: together(base, chosen),
        stats: Enum.reduce(lines, Stats.new(), &Stats.see(&2, &1)),
        limit: opts[:limit] || @limit,
        exchanges: exchanges,
        counts: %{},
        events: %{},
        work: nil,
        quick: nil,
        cut_in: nil,
        first: nil,
        asking: %{},
        subscribers: %{},
        waiting: []
      }

      s = put_settings(s)

      # what was not decided before the restart waits again
      # an event of a ledger from before events were in it is not there to go again
      lost = for t <- turns, not Turn.person?(t), not Turn.ended?(t), stored[t.event] == nil, do: t.id

      turns =
        Enum.map(turns, &if(&1.id in lost, do: Turn.fail(&1, "stopped before it was answered"), else: &1))

      events =
        for t <- turns,
            not Turn.person?(t),
            not Turn.ended?(t),
            into: %{},
            do: {t.id, waits(s, stored[t.event], t.event, came_at(t.at))}

      {:ok, %{s | turns: turns, events: events}, {:continue, :go}}
    else
      {:error, reason} -> {:stop, reason}
    end
  end

  # what was set before a restart, less what does not fit any more, since the description may have changed
  defp still(said, env) do
    Map.filter(said, fn {name, value} ->
      fits? = match?({:ok, _}, checked(env, %{name => value}))

      if not fits?,
        do: Logger.warning("the setting #{name} from before the restart does not fit any more, and is left out")

      fits?
    end)
  end

  defp checked(env, given) do
    {own, more} = if(is_map(given), do: Map.split(given, ~w(senses rules agent)), else: {%{}, given})

    with {:ok, _} <- check_settings(more),
         :ok <-
           if(env, do: Environment.check_settings(env, own), else: if(own == %{}, do: :ok, else: check_settings(own))),
         do: {:ok, given}
  end

  # of the sources, what was set of each lies over what is said of it
  defp together(base, set) do
    Map.merge(base, set, fn
      "senses", a, b -> Map.merge(a, b, fn _, a, b -> Map.merge(a, b) end)
      "agent", a, b -> Environment.Agent.together(a, b)
      _, _, b -> b
    end)
  end

  # the rules and how the model goes about its work are settings too, and are used from the next event on
  defp put_settings(s) do
    put = fn
      nil -> nil
      loop -> %{loop | tiers: for({m, state} <- loop.tiers, do: {m, set(m, state, s)})}
    end

    %{s | loop: put.(s.loop), lanes: s.lanes |> Map.update!(:quick, put) |> Map.update!(:slow, put)}
  end

  defp set(Cascode.Tier.RuleMatch, _, %{settings: %{"rules" => rules}}), do: rules
  # from what it was at the start, so that what is taken back is gone
  defp set(Cascode.Tier.System2, state, %{agent: agent, chosen: chosen}) do
    state = if agent, do: Environment.Agent.put(agent, chosen["agent"]), else: state
    %{state | choice: chosen["model"]}
  end

  defp set(_, state, _), do: state

  defp came_at(nil), do: System.os_time(:millisecond)

  defp came_at(at) do
    {:ok, at, _} = DateTime.from_iso8601(at)
    DateTime.to_unix(at, :millisecond)
  end

  # open when this conversation was marked and nothing private came in since, as far as the ledger says
  defp restore_label(lines) do
    Enum.reduce(lines, :private, fn
      %{"entry" => %{"kind" => "conversation"}}, _ -> :private
      %{"entry" => %{"kind" => "label", "label" => "open"}}, _ -> :open
      %{"entry" => %{"kind" => "private"}}, _ -> :private
      _, label -> label
    end)
  end

  defp start_now(nil), do: {:ok, nil}
  defp start_now(opts), do: Now.start_link(Keyword.put(opts, :tell, self()))

  # asked for by the session's name for it, since it may be started again
  defp tell_now(tiers, session) do
    text = fn about -> if now = now(session), do: Now.text(now, about), else: {:ok, ""} end
    for {m, o} <- tiers, do: {m, if(m == Cascode.Tier.System2, do: Keyword.put(o, :now, text), else: o)}
  end

  # the levels before System 2 make the quick lane; it is all of them when there is no System 2, and none when there is
  # nothing before it. Nothing of it is watched by the session: it is not System 2's work
  defp lanes(loop, watcher) do
    {quick, slow} = Enum.split_while(loop.tiers, fn {module, _} -> module != Cascode.Tier.System2 end)
    unwatched = %{loop | hooks: List.delete(loop.hooks, watcher)}

    cond do
      quick == [] -> %{quick: nil, slow: loop}
      slow == [] -> %{quick: %{unwatched | tiers: quick}, pass: false, slow: nil}
      true -> %{quick: %{unwatched | tiers: quick}, pass: true, slow: %{loop | tiers: slow}}
    end
  end

  # an event is as old as it says, and at least as old as it has been here
  defp waits(s, event, seq, came) do
    born = min(Environment.born(event) || came, came)
    lane = if s.lanes.quick, do: :quick, else: :slow
    # the quick levels and those after them are one trace
    %{event: event, seq: seq, lane: lane, tried: nil, born: born, trace: Trace.from(event)}
  end

  defp guard(_session, [], _wait), do: []

  defp guard(session, ask, wait) do
    [
      {"PreToolUse",
       fn event ->
         name = Guard.called(event["tool"], event["arguments"])
         if name in ask, do: GenServer.call(session, {:ask, event, name, wait}, :infinity), else: :ok
       end}
    ]
  end

  # what acts after strangers' text was read (`Cascode.System2.Guard`) waits for the same person, once: a tool in `ask` was asked about just now.
  # It is no hook of the loop, so it is there off the record too
  defp ask_person(tiers, session, ask, wait) do
    person = fn event ->
      name = Guard.called(event["tool"], event["arguments"])
      if name in ask, do: :ok, else: GenServer.call(session, {:ask, event, name, wait}, :infinity)
    end

    for {m, o} <- tiers do
      {m, if(m == Cascode.Tier.System2 and o[:guard] in [nil, true], do: Keyword.put(o, :guard, person), else: o)}
    end
  end

  @impl true
  def handle_continue(:go, s), do: {:noreply, s |> next_quick() |> next()}

  @impl true
  def handle_call({:say, text}, _from, s) do
    if s.environment && not Environment.person?(s.environment),
      do: {:reply, {:error, "there is no person in this environment, so it takes no messages"}, s},
      else: said(text, s)
  end

  def handle_call({:event, event, replace?, how}, _from, s) do
    with {:ok, event} <- takes(s, event, how), {:ok, s} <- count(s, event["source"]) do
      {id, s} = came_in(s, event, %{}, replace?)
      {:reply, {:ok, id}, s}
    else
      {:error, why} = error ->
        why = with {_, why} <- why, do: why
        {:reply, error, %{s | stats: Stats.refused(s.stats, event["source"], why)}}
    end
  end

  # what an action did is always written down. The levels are asked about it when the environment senses its own actions, and
  # not for ever: after so many that led to one another it is only noted
  def handle_call({:acted, event, decision}, _from, s) do
    led = Ledger.fetch(s.loop.ledger, decision)["event"]
    chain = ((led && Ledger.fetch(s.loop.ledger, led)["chain"]) || 0) + 1
    more = %{"after" => decision, "chain" => chain}

    noted =
      cond do
        Environment.own_actions(s.environment) == nil -> "not sensed"
        chain > s.environment.chain -> "#{s.environment.chain} actions led to this one"
        true -> nil
      end

    with nil <- noted, {:ok, event} <- takes(s, event, :own), {:ok, s} <- count(s, event["source"]) do
      {_, s} = came_in(s, event, more, false)
      {:reply, :ok, s}
    else
      why ->
        why = with({:error, why} <- why, do: with({_, why} <- why, do: why))
        # what is forgotten of an action is, also when nobody is asked about it
        event = with({:ok, kept} <- Environment.take(s.environment, event, :own), do: kept, else: (_ -> event))

        {:ok, _, _} =
          Ledger.append(s.loop.ledger, Map.merge(more, %{"kind" => "event", "event" => event, "noted" => why}))

        {:reply, :ok, s}
    end
  end

  def handle_call({:on?, source}, _from, s), do: {:reply, s.settings["senses"][source]["on"] != false, s}
  def handle_call(:environment, _from, s), do: {:reply, s.environment && %{s.environment | salt: nil}, s}

  def handle_call(:stats, _from, s) do
    waiting = Enum.count(s.turns, &(not Turn.ended?(&1)))
    {:reply, Stats.show(s.stats, waiting), s}
  end

  def handle_call(:chosen, _from, s), do: {:reply, s.chosen, s}

  def handle_call({:preview, %{"source" => "person", "type" => "message"} = event}, _from, s) do
    text = is_map(event["data"]) && event["data"]["text"]

    cond do
      not is_binary(text) or String.trim(text) == "" ->
        {:reply, {:error, "data.text: missing"}, s}

      s.environment && not Environment.person?(s.environment) ->
        {:reply, {:error, "there is no person in this environment"}, s}

      true ->
        {:reply, {:ok, event, message_input(s, text), s.loop, false}, s}
    end
  end

  def handle_call({:preview, event}, _from, s) do
    env = s.environment

    case if(env, do: Environment.take(env, event, :own), else: {:ok, event}) do
      {:ok, event} ->
        {:reply, {:ok, event, event_input(s, event), s.loop, s.settings["senses"][event["source"]]["on"] == false}, s}

      error ->
        {:reply, error, s}
    end
  end

  def handle_call({:await, id}, from, s) do
    case find(s, id) do
      %{} = turn ->
        if Turn.ended?(turn), do: {:reply, turn, s}, else: {:noreply, %{s | waiting: [{id, from} | s.waiting]}}

      nil ->
        {:reply, nil, s}
    end
  end

  def handle_call({:interrupt, heard}, _from, s), do: {:reply, :ok, stop_work(s, false, "request", heard)}

  def handle_call({:run, _message}, _from, %{work: nil} = s), do: {:reply, {:error, "it works on nothing now"}, s}

  def handle_call({:run, message}, _from, s) do
    :ok =
      case message do
        {:add, text} -> Cascode.add(s.work.pid, text)
        :hold -> Cascode.hold(s.work.pid)
        :go_on -> Cascode.go_on(s.work.pid)
      end

    {:reply, :ok, s}
  end

  def handle_call(:new, _from, s) do
    {:ok, _, _} = Ledger.append(s.loop.ledger, %{"kind" => "conversation"})
    {gone, kept} = Enum.split_with(s.turns, &(Turn.person?(&1) or Turn.ended?(&1)))
    gone = MapSet.new(gone, & &1.id)
    {forgot, waiting} = Enum.split_with(s.waiting, fn {id, _} -> id in gone end)
    for {_, from} <- forgot, do: GenServer.reply(from, nil)
    s = if s.work && s.work.id in gone, do: stop_work(s, false, "conversation"), else: s
    {:reply, :ok, tell(%{s | turns: kept, waiting: waiting, label: :private}, :new)}
  end

  # what another session like it is started with, with what was set since
  def handle_call(:start, _from, %{owner: nil} = s),
    do: {:reply, {:ok, s.start |> Keyword.delete(:name) |> Keyword.put(:chosen, s.chosen)}, s}

  def handle_call(:start, _from, s), do: {:reply, {:error, "this is off the record already"}, s}
  def handle_call(:off_record?, _from, s), do: {:reply, s.owner != nil, s}

  def handle_call(:system2, _from, s) do
    opts = Enum.find_value(s.loop.tiers, fn {m, state} -> m == Cascode.Tier.System2 && state end)
    {:reply, {opts, Recipes.private?(message_input(s, ""), s.unmarked)}, s}
  end

  def handle_call(:label, _from, s), do: {:reply, s.label, s}

  def handle_call(:marking, _from, s), do: {:reply, if(s.labels, do: s.label), s}

  def handle_call(:mark, _from, s) do
    cond do
      not s.labels ->
        {:reply, {:error, :no_labels}, s}

      s.label == :open ->
        {:reply, :ok, s}

      Enum.any?(s.turns, &Turn.person?/1) ->
        {:reply, {:error, :private}, s}

      true ->
        {:ok, _, _} = Ledger.append(s.loop.ledger, %{"kind" => "label", "label" => "open"})
        {:reply, :ok, %{s | label: :open}}
    end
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

  def handle_call({:teach, seq, answer, source}, _from, s) do
    with {:ok, _} <- decided(s.loop.ledger, %{"decision" => seq}) do
      input = Ledger.fetch(s.loop.ledger, seq)["input"]
      {:ok, loop} = Cascode.teach(s.loop, input, answer, source, decision: seq)
      {:reply, :ok, %{s | loop: loop, lanes: lanes(loop, {:all, self()})}}
    else
      {:error, {:missing, why}} -> {:reply, {:error, why}, s}
    end
  end

  def handle_call({:outcome, about, outcome}, _from, s) do
    case decided(s.loop.ledger, about) do
      {:ok, seq} ->
        {:ok, _} = Cascode.outcome(s.loop, seq, outcome)
        {:reply, {:ok, seq}, s}

      missing ->
        {:reply, missing, s}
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
    # one that is no step of a run is the action of a decision
    call = if event["run"], do: call, else: Map.put(call, :decision, event["decision"])
    # why it is asked, when it is because of what was read
    call = if event["untrusted"], do: Map.put(call, :untrusted, event["untrusted"]), else: call
    timer = Process.send_after(self(), {:unanswered, id, div(wait, 1000)}, wait)

    {:noreply,
     put_in(s.asking[id], %{call: call, from: from, ref: Process.monitor(pid), timer: timer}) |> tell_asking()}
  end

  def handle_call(:view, _from, s), do: {:reply, show(s, nil), s}

  def handle_call({:subscribe, filter}, {pid, _}, s),
    do: {:reply, show(s, filter), put_in(s.subscribers[Process.monitor(pid)], {pid, filter})}

  def handle_call({:entry, seq}, _from, s), do: {:reply, Ledger.fetch(s.loop.ledger, seq), s}

  def handle_call(:loop, _from, s), do: {:reply, s.loop, s}
  def handle_call(:now, _from, s), do: {:reply, s.now, s}
  def handle_call(:settings, _from, s), do: {:reply, s.settings, s}

  def handle_call({:configure, settings}, _from, s) do
    case checked(s.environment, settings) do
      {:ok, _} ->
        # how it cuts in is one choice, so the two of it are set together
        cuts =
          if Map.take(settings, ~w(interrupt messages)) == %{},
            do: %{},
            else: Map.take(s.settings, ~w(interrupt messages))

        s = choose(s, together(s.chosen, Map.merge(cuts, settings)))
        {:reply, {:ok, s.settings}, s}

      error ->
        {:reply, error, s}
    end
  end

  def handle_call({:reset, names}, _from, s) do
    s = choose(s, if(names, do: Map.drop(s.chosen, names), else: %{}))
    {:reply, {:ok, s.settings}, s}
  end

  # the ledger has only what was set, so that the rest goes on following what the session is started with
  defp choose(s, chosen) do
    {:ok, _, _} = Ledger.append(s.loop.ledger, %{"kind" => "settings", "settings" => chosen})
    put_settings(%{s | chosen: chosen, settings: together(s.base, chosen)})
  end

  @impl true
  def handle_info({Ledger, line}, s), do: heard(line, %{s | stats: Stats.see(s.stats, line)})
  def handle_info({:cascode, event}, s), do: {:noreply, at_work(s, &Turn.hear(&1, event))}

  def handle_info({ref, result}, %{quick: %{ref: ref, id: id}} = s) do
    Process.demonitor(ref, [:flush])
    s = %{s | quick: nil}

    s =
      case result do
        {:pass, tried} ->
          s = update_in(s.events[id], &%{&1 | lane: :slow, tried: tried})
          s = put(s, id, &%{&1 | state: :waiting, doing: "waiting for System 2"})
          arrived(s, find(s, id))

        {decision, _loop} ->
          came(s, decision, %{})
          %{s | events: Map.delete(s.events, id)}
      end

    {:noreply, next_quick(s)}
  end

  def handle_info({ref, decision}, %{work: %{ref: ref} = work} = s) do
    Process.demonitor(ref, [:flush])
    came(s, decision, work)
    s = if decision["by"]["private"], do: %{s | label: :private}, else: s
    s = %{s | work: nil}
    # a stop may come when the work is done and only its result is on its way: that is not done twice
    again? = work.again and decision["by"]["reason"] == "interrupted" and find(s, work.id) != nil
    s = if again?, do: again(s, work.id), else: %{s | events: Map.delete(s.events, work.id)}
    {:noreply, next(s)}
  end

  def handle_info({:DOWN, ref, _, pid, _}, %{quick: %{ref: ref, id: id}} = s) do
    reap(pid)
    s = put(%{s | quick: nil, events: Map.delete(s.events, id)}, id, &Turn.fail(&1, "the loop crashed"))
    {:noreply, next_quick(s)}
  end

  def handle_info({:DOWN, ref, _, pid, _}, %{work: %{ref: ref} = work} = s) do
    reap(pid)
    s = s |> at_work(&Turn.fail(&1, "the loop crashed")) |> Map.put(:work, nil)
    {:noreply, next(%{s | events: Map.delete(s.events, work.id)})}
  end

  def handle_info({:DOWN, ref, _, _, _}, %{owner: ref} = s), do: {:stop, :normal, s}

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

  # the time to cut in has come, and nothing came since that started it again
  def handle_info({:cut_in, token}, %{cut_in: token} = s) do
    s = %{s | cut_in: nil}
    turn = s.work && up_next(s)
    {:noreply, if(turn && cut_in(s, turn) != "never", do: cut(s, turn), else: s)}
  end

  def handle_info({Now, pid, things}, %{now: pid} = s), do: {:noreply, tell(%{s | lit: things}, {:now, things})}

  # the loop goes on without what was active, and with a new picture
  def handle_info({:EXIT, pid, _}, %{now: pid} = s) when is_pid(pid) do
    {:ok, now} = start_now(s.opts[:now])
    {:noreply, tell(%{s | now: now, lit: []}, {:now, []})}
  end

  # a decision that crashes is told of by its monitor; without its ledger, or a hook's process, a session is not whole
  def handle_info({:EXIT, pid, reason}, s) do
    ours = Enum.any?([s.work, s.quick], &(&1 && &1.pid == pid))
    if reason == :normal or ours, do: {:noreply, s}, else: {:stop, reason, s}
  end

  def handle_info(_, s), do: {:noreply, s}

  ## What the ledger says

  # what comes of a decision, whenever
  defp heard(%{"entry" => %{"kind" => "outcome", "decision" => seq}} = line, s) do
    turn = Enum.find(s.turns, &(&1.decision == seq))
    {:noreply, if(turn, do: put(s, turn.id, &Turn.see(&1, line)), else: s)}
  end

  defp heard(%{"entry" => %{"kind" => kind, "after" => seq}} = line, s) when kind in ~w(action event) do
    turn = Enum.find(s.turns, &(&1.decision == seq))
    {:noreply, if(turn, do: put(s, turn.id, &Turn.see(&1, line)), else: s)}
  end

  # something private came in, in the middle of a run: the conversation is private from here on
  defp heard(%{"entry" => %{"kind" => "private"}}, s), do: {:noreply, %{s | label: :private}}

  # a decision is about its event's turn, in whichever lane it was made
  defp heard(%{"entry" => %{"kind" => "decision", "event" => seq}} = line, s) when is_integer(seq) do
    case Enum.find(s.turns, &(&1.event == seq and &1.state == :working)) do
      %{id: id} -> {:noreply, put(s, id, &Turn.see(&1, line))}
      nil -> {:noreply, at_work(s, &Turn.see(&1, line))}
    end
  end

  # the rest is about what System 2 is working on
  defp heard(line, s) do
    s = if s.work, do: update_in(s.work.runs, &Outcome.hear(&1, line["seq"], line["entry"])), else: s
    {:noreply, at_work(s, &Turn.see(&1, line))}
  end

  @impl true
  def terminate(_reason, s) do
    for work <- [s.work, s.quick], work, do: Process.exit(work.pid, :kill)
    :ok
  end

  # a report of a crash leaves out what was said, and the keys in the options
  @impl true
  def format_status(status),
    do: Map.new(status, fn {k, v} -> {k, if(k in [:state, :message, :log], do: :left_out, else: v)} end)

  defp reap(pid) do
    Process.unlink(pid)
    receive(do: ({:EXIT, ^pid, _} -> :ok), after: (0 -> :ok))
  end

  ## The lanes

  # an event has waited as long as it may, or was too old as it came: it is dropped, not acted on. This is looked at when
  # something could be begun, so nothing is begun too late
  defp expire(%{environment: nil} = s), do: s

  defp expire(s) do
    now = System.os_time(:millisecond)

    old =
      for {id, e} <- s.events,
          age = s.settings["senses"][e.event["source"]]["age_ms"],
          now - e.born > age,
          do: {id, e.seq}

    Enum.reduce(old, s, fn {id, seq}, s ->
      if match?(%{state: :waiting}, find(s, id)) do
        {:ok, _, _} = Ledger.append(s.loop.ledger, %{"kind" => "dropped", "event" => seq, "why" => "too old"})
        put(%{s | events: Map.delete(s.events, id)}, id, &Turn.old/1)
      else
        s
      end
    end)
  end

  # the quick levels take the events one by one, in the order they came
  defp next_quick(%{quick: nil, lanes: %{quick: quick} = lanes} = s) when quick != nil do
    s = expire(s)

    case Enum.find(s.turns, &(&1.state == :waiting and s.events[&1.id][:lane] == :quick)) do
      nil ->
        s

      turn ->
        e = s.events[turn.id]
        s = put(s, turn.id, &%{&1 | state: :working, doing: "looking at it"})
        input = event_input(s, e.event)
        now = {s.now, s.unmarked}

        task =
          Task.async(fn ->
            Cascode.decide(quick, input, event: e.seq, trace: e.trace, pass: lanes.pass, lit: lit(now, input))
          end)

        %{s | quick: %{id: turn.id, ref: task.ref, pid: task.pid}}
    end
  end

  defp next_quick(s), do: s

  defp said(text, s) do
    {:ok, seq, _} =
      Ledger.append(s.loop.ledger, %{"kind" => "event", "event" => Event.new("message", "person", %{"text" => text})})

    if s.now, do: Now.event(s.now, text)

    turn = %{Turn.new(s.next, text) | event: seq, at: at(s, seq)}
    s = put(%{s | next: s.next + 1, turns: s.turns ++ [turn]}, turn.id, & &1)
    {:reply, {:ok, turn.id}, arrived(s, turn)}
  end

  # another source's event: into the ledger, and down the levels
  defp came_in(s, event, more, replace?) do
    s = if replace?, do: replace(s, event), else: s
    {:ok, seq, _} = Ledger.append(s.loop.ledger, Map.merge(more, %{"kind" => "event", "event" => event}))
    if s.now, do: Now.event(s.now, event)
    at = at(s, seq)
    turn = %{Turn.new(s.next, Event.label(event), event) | event: seq, at: at}

    s = %{
      s
      | next: s.next + 1,
        turns: forget(s.turns) ++ [turn],
        events: Map.put(s.events, turn.id, waits(s, event, seq, came_at(at)))
    }

    s = put(s, turn.id, & &1)
    {turn.id, if(s.lanes.quick, do: next_quick(s), else: arrived(s, turn))}
  end

  defp at(s, seq), do: s.loop.ledger |> Ledger.at(seq) |> DateTime.to_iso8601()

  # something has come to wait for System 2: it starts it, or cuts in, or waits, as the settings say
  defp arrived(%{work: nil} = s, _turn), do: next(s)

  defp arrived(s, turn) do
    s = expire(s)

    case if(match?(%{state: :waiting}, find(s, turn.id)), do: cut_in(s, turn), else: "never") do
      "never" ->
        s

      0 ->
        cut(s, turn)

      ms ->
        # a later one starts the time again; the earlier token is no longer the one that counts
        token = make_ref()
        Process.send_after(self(), {:cut_in, token}, ms)
        %{s | cut_in: token}
    end
  end

  defp cut_in(s, turn) do
    about = Turn.about(turn)
    Enum.find_value(s.settings["interrupt"], "never", &(Filter.matches?(&1["filter"], about) && &1["cut_in"]))
  end

  # what stopped it goes next; what was stopped goes again after it, unless a message took its place
  defp cut(%{work: nil} = s, _by), do: s

  defp cut(s, by) do
    kind = if Turn.person?(by), do: "message", else: "event"
    # what is no longer shown (another conversation began) does not go again
    at = find(s, s.work.id)
    taken = at == nil or (Turn.person?(at) and Turn.person?(by) and s.settings["messages"] == "last")
    stop_work(%{s | first: by.id}, not taken, kind)
  end

  # an event goes again in its own turn; a message as a new one, since the ledger has the first as interrupted
  defp again(s, id) do
    turn = find(s, id)

    if Turn.person?(turn) do
      s = put(s, id, &%{&1 | state: :interrupted, why: "put back", doing: nil})
      copy = %{Turn.new(s.next, turn.text) | event: turn.event, at: turn.at}
      put(%{s | next: s.next + 1, turns: s.turns ++ [copy]}, copy.id, & &1)
    else
      s = update_in(s.events[id], &%{&1 | lane: :slow})
      put(s, id, &%{Turn.again(&1) | doing: "waiting for System 2"})
    end
  end

  defp up_next(s) do
    waiting = for %{state: :waiting} = t <- s.turns, slow?(s, t), do: t

    case Enum.split_with(waiting, &Turn.person?/1) do
      _ when s.first != nil ->
        Enum.find(waiting, &(&1.id == s.first)) || up_next(%{s | first: nil})

      {[], events} ->
        List.first(events)

      {said, _} ->
        if s.settings["messages"] == "last", do: List.last(said), else: hd(said)
    end
  end

  defp slow?(s, turn), do: Turn.person?(turn) or s.events[turn.id][:lane] == :slow

  # System 2 takes a person's messages first, then the events, one at a time
  defp next(%{work: nil} = s) do
    s = expire(s)

    case up_next(s) do
      nil ->
        s

      turn ->
        s = %{s | first: nil}
        if Turn.person?(turn), do: message(s, turn), else: event_work(s, turn)
    end
  end

  defp next(s), do: s

  defp message(s, turn) do
    {before, _} = Enum.split_while(s.turns, &(&1.id != turn.id))
    said = for t <- before, Turn.person?(t), t.why != "put back", do: t.id

    # with "last", what was said before it and never sent goes along as said
    s = Enum.reduce(said, s, &put(&2, &1, fn t -> if t.state == :waiting, do: %{t | state: :interrupted}, else: t end))
    s = put(s, turn.id, &%{&1 | state: :working, doing: "reading your message"})
    earlier = Enum.map(said, &find(s, &1))
    input = message_input(s, turn.text)

    input =
      if earlier == [],
        do: input,
        else: Map.put(input, "earlier", earlier |> recent(s.exchanges) |> Enum.map(&exchange/1))

    work(s, turn.id, s.loop, input, event: turn.event)
  end

  # with labels, a message has the conversation's, whatever `:input` says
  defp message_input(s, text) do
    input = Map.put(s.input, "text", text)
    if s.labels, do: Map.put(input, "private", s.label != :open), else: input
  end

  defp event_work(s, turn) do
    e = s.events[turn.id]
    s = put(s, turn.id, &%{&1 | state: :working, doing: "thinking about it"})
    input = event_input(s, e.event)

    if e.tried && s.lanes.slow,
      do: work(s, turn.id, s.lanes.slow, input, event: e.seq, trace: e.trace, tried: e.tried),
      else: work(s, turn.id, s.loop, input, event: e.seq, trace: e.trace)
  end

  # with labels, an event cannot mark itself: its source may be a model, or what one wrote
  defp event_input(%{labels: true} = s, event),
    do: marked(s, Map.merge(s.input, Map.delete(Event.input(event), "private")))

  defp event_input(s, event), do: marked(s, Map.merge(s.input, Event.input(event)))

  # nor can one say that it is not by strangers
  defp marked(%{input: %{"untrusted" => true}}, input), do: Map.put(input, "untrusted", true)
  defp marked(_s, input), do: input

  defp work(s, id, loop, input, opts) do
    now = {s.now, s.unmarked}
    # it has only the decision to give back: what it taught nobody is in the ledger
    task = Task.async(fn -> loop |> Cascode.decide(input, [lit: lit(now, input)] ++ opts) |> elem(0) end)
    %{s | work: %{id: id, ref: task.ref, pid: task.pid, again: false, stopped: nil, runs: %{}}}
  end

  # what is active once the event has been taken in, for the ledger. The entry of a decision that is not private is shown to runs
  # that are not, so it holds no private thing either
  defp lit({nil, _}, _input), do: nil

  defp lit({now, unmarked}, input),
    do: now |> Now.lit(20, private: Recipes.private?(input, unmarked)) |> Now.record()

  # a newer event takes the place of one like it that has not been started
  defp replace(s, event) do
    about = Map.take(event, ~w(source type subject))

    case Enum.find(s.turns, &(&1.state == :waiting and not Turn.person?(&1) and Turn.about(&1) == about)) do
      nil ->
        s

      turn ->
        {:ok, _, _} = Ledger.append(s.loop.ledger, %{"kind" => "dropped", "event" => turn.event, "why" => "replaced"})
        s = put(%{s | events: Map.delete(s.events, turn.id)}, turn.id, &%{&1 | state: :interrupted, why: "replaced"})
        %{s | turns: Enum.reject(s.turns, &(&1.id == turn.id))}
    end
  end

  # an environment takes what is described there, from a source that is on
  defp takes(%{environment: nil}, event, _how), do: {:ok, event}

  defp takes(s, %{"source" => source} = event, how) do
    with {:ok, _} = taken <- Environment.take(s.environment, event, how) do
      if s.settings["senses"][source]["on"], do: taken, else: {:error, {:off, "#{source} is off"}}
    end
  end

  # a source may send so many events in a while
  defp count(s, source) do
    {most, ms} =
      case s.settings["senses"][source]["limit"] do
        %{"count" => most, "ms" => ms} -> {most, ms}
        nil -> s.limit
      end

    now = System.monotonic_time(:millisecond)

    case s.counts[source] do
      {start, n} when now - start < ms and n >= most ->
        {:error, {:too_many, "#{source} sent #{most} events in #{ms} ms"}}

      {start, n} when now - start < ms ->
        {:ok, put_in(s.counts[source], {start, n + 1})}

      _ ->
        {:ok, put_in(s.counts[source], {now, 1})}
    end
  end

  # the oldest ended turns of other sources go, past the most that are kept
  defp forget(turns) do
    ended = for t <- turns, not Turn.person?(t), Turn.ended?(t), do: t.id
    gone = MapSet.new(Enum.take(ended, max(length(ended) - @kept + 1, 0)))
    Enum.reject(turns, &(&1.id in gone))
  end

  defp recent(turns, n), do: Enum.drop(turns, max(div(length(turns), n) - 1, 0) * n)

  # the loop has it in its ledger, with what was looked up for it
  defp exchange(%{decision: seq}) when is_integer(seq), do: seq
  defp exchange(t), do: %{"text" => t.text, "reply" => "(no answer: #{t.why || "interrupted"})"}

  # the calls that wait are refused first: their run is stopped, and nobody would hear a later yes
  defp stop_work(s, again, by, heard \\ nil)
  defp stop_work(%{work: nil} = s, _again, _by, _heard), do: s

  defp stop_work(s, again, by, heard) do
    # an action that waits for a yes is no part of the run
    runs = for {id, a} <- s.asking, a.call.run, do: id
    s = Enum.reduce(runs, s, &close(&2, &1, {:block, "interrupted"}, "session"))
    Cascode.interrupt(s.work.pid, heard)
    # it may be stopped twice before it ends: the first says what stopped it, and any may say that it does not go again
    again = again and (s.work.stopped == nil or s.work.again)
    %{s | work: %{s.work | again: again, stopped: s.work.stopped || by}}
  end

  defp close(s, id, answer, who) do
    {asked, s} = pop_in(s.asking[id])
    Process.demonitor(asked.ref, [:flush])
    Process.cancel_timer(asked.timer)
    entry = %{"kind" => "permission", "tool" => asked.call.tool, "yes" => answer == :ok, "by" => who}
    entry = with {:block, reason} <- answer, do: Map.put(entry, "reason", reason), else: (:ok -> entry)
    about = if asked.call.run, do: %{"run" => asked.call.run}, else: %{"decision" => asked.call.decision}
    {:ok, _, _} = Ledger.append(s.loop.ledger, Map.merge(entry, about))
    GenServer.reply(asked.from, answer)
    tell_asking(s)
  end

  # what the session saw of it goes into the ledger beside the decision, before the next is begun
  defp came(s, %{"seq" => seq} = decision, work) do
    [from, to] = for n <- [decision["event"], seq], do: Ledger.at(s.loop.ledger, n)
    waited = if from && to, do: max(DateTime.diff(to, from, :millisecond), 0)
    if s.now && is_binary(decision["by"]["text"]), do: Now.answer(s.now, decision["by"]["text"])
    {:ok, _} = Cascode.outcome(s.loop, seq, Outcome.of(decision, Map.put(work, :waited, waited)))
  end

  # the decision an outcome is about, by its number or by its event's id and source
  defp decided(ledger, %{"decision" => seq}) when is_integer(seq) do
    case Ledger.fetch(ledger, seq) do
      %{"kind" => "decision"} -> {:ok, seq}
      _ -> {:error, {:missing, "no decision #{seq}"}}
    end
  end

  defp decided(ledger, %{"event" => id, "source" => source}) when is_binary(id) and is_binary(source) do
    lines = Ledger.read(ledger.path)

    events =
      for %{"seq" => n, "entry" => %{"kind" => "event", "event" => %{"id" => ^id, "source" => ^source}}} <- lines, do: n

    with [_ | _] <- events,
         last = List.last(events),
         [_ | _] = seqs <- for(%{"seq" => n, "entry" => %{"kind" => "decision", "event" => ^last}} <- lines, do: n) do
      {:ok, List.last(seqs)}
    else
      _ when events == [] -> {:error, {:missing, "no event #{id} from #{source}"}}
      _ -> {:error, {:missing, "event #{id} from #{source} has no decision yet"}}
    end
  end

  defp decided(_, _), do: {:error, ~s(name a "decision" number, or an "event" id with its "source")}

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

  defp tell_asking(s), do: tell(s, {:asking, show(s, nil).asking})

  defp tell(s, {:turn, turn} = change) do
    about = Turn.about(turn)
    for {_, {pid, filter}} <- s.subscribers, Filter.matches?(filter, about), do: send(pid, {__MODULE__, self(), change})
    s
  end

  defp tell(s, change) do
    for {_, {pid, nil}} <- s.subscribers, do: send(pid, {__MODULE__, self(), change})
    s
  end

  defp show(s, filter) do
    turns = for t <- s.turns, Filter.matches?(filter, Turn.about(t)), do: t
    asking = if filter, do: [], else: for({_, a} <- Enum.sort_by(s.asking, &elem(&1, 0)), do: a.call)
    %{turns: turns, asking: asking, now: if(filter, do: nil, else: s.lit)}
  end
end
