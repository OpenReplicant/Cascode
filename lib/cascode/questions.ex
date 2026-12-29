defmodule Cascode.Questions do
  @moduledoc """
  Which questions are worth asking now. An event says what is so (features); patterns over the features, as data, wake the questions that these make
  possible; each question that is woken runs in a process of its own; and what it finds is features again, which may wake others. What no pattern asks for stays
  asleep and costs nothing.

      {Cascode.Questions, name: :asks, ask: &MyAgent.ask/3, lanes: %{"gpu" => 1}, questions: %{
        "laptop"  => %{"when" => %{"field" => "app", "in" => ["editor", "terminal"]}, "gives" => %{"at_desk" => true}},
        "who"     => %{"when" => %{"field" => "camera.people", "gt" => 1}, "cost_ms" => 40},
        "topic"   => %{"when" => %{"all" => [%{"field" => "heard", "exists" => true}, %{"field" => "at_desk", "eq" => true}]},
                       "lane" => "gpu", "cost_ms" => 900, "worth" => 2},
        "silence" => %{"when" => %{"field" => "heard", "exists" => true}, "for_ms" => 60_000, "gives" => %{"quiet" => true}}}}

      {:ok, event} = Cascode.Questions.tell(:asks, %{"app" => "editor", "camera.people" => 2}, budget_ms: 800)

  A question has:

  - `when`: a `Cascode.Condition` over the features. It is checked only when a feature it names changed, so ten thousand of them cost no more than the few that are
    about what just happened. `looks_at`: more features that it is asked again for.
  - `gives`: features that are so as long as `when` holds, and go when it no longer does: a rule, with nothing to ask. Or nothing, and then `:ask` is called, with its
    name, the features and the question: it returns `{:ok, features}` or `:unknown`.
  - `for_ms`: only once `when` held for this long with nothing in it changed, which is how silence is noticed. It then has a budget of its own.
  - `cost_ms` (100): how long it takes, until that has been measured; `worth` (1): how much its answer matters; `lane`: the slow thing it shares with others, such as a
    model on the one GPU. `again_ms`: the least time between two askings.

  **The budget** of an event (`:budget_ms`, 2,000) holds for all that comes of it. A question that has no lane starts at once. For a lane it waits, and when there is
  room the one with the most to gain for its time goes first: `worth`, times how often its answer changed anything so far, by the time it takes. One that cannot
  be done in the time left is not begun, and one that takes longer is stopped. `:deep` (6) is how many questions may follow from one another.

  A process that calls `subscribe/1` gets `{Cascode.Questions, pid, told}`, whose `"what"` is `told`, `gone`, `asked`, `answered`, `unknown`, `late`, `failed`, `deep`, or
  `settled` once nothing of an event is left to come. `:then` is `{module, state}`: `module.hear(state, changed, gone, at)` is called in between with every change and
  gives `{features, state}`, for what adds things up, such as `Cascode.Situations`.
  """
  use GenServer
  alias Cascode.{Condition, Options}

  @keys ~w(when looks_at gives for_ms cost_ms worth lane again_ms asks)

  def start_link(opts) do
    {name, opts} = Keyword.split(opts, [:name])
    opts = Options.validate!(opts, [:questions, :then, ask: nil, lanes: %{}, budget_ms: 2_000, deep: 6])
    check!(opts[:questions], opts[:lanes], opts[:ask])
    GenServer.start_link(__MODULE__, opts, name)
  end

  @doc "Raises `ArgumentError` unless these are questions by name; gives them back."
  def check!(questions, lanes \\ %{}, ask \\ nil) do
    is_map(questions) || raise ArgumentError, "questions are a map, by name"

    for {name, q} <- questions do
      why = &raise(ArgumentError, "the question #{inspect(name)} #{&1}")
      is_map(q) || why.("is a map")
      Map.keys(q) -- @keys == [] || why.("has only #{Enum.join(@keys, ", ")}")
      is_map(q["when"]) || why.("has a `when`")
      Condition.check!(q["when"])
      (is_map(q["gives"]) or (q["gives"] == nil and is_function(ask, 3))) || why.("has `gives`, or there is an `:ask`")
      (q["lane"] == nil or is_map_key(lanes, q["lane"])) || why.("has a `lane` that is not one of `:lanes`")

      for k <- ~w(for_ms cost_ms worth again_ms), q[k] != nil do
        (is_number(q[k]) and q[k] > 0) || why.("has a `#{k}` that is no number above 0")
      end
    end

    questions
  end

  @doc "Says what is so: features by name (`camera.people`), `nil` for one that is no longer known. `{:ok, event}`. Options: `:budget_ms`."
  def tell(pid, %{} = features, opts \\ []), do: GenServer.call(pid, {:tell, features, opts})

  @doc "What is known now, by name."
  def features(pid), do: GenServer.call(pid, :features)

  @doc "Other questions from now on, such as one that was learned. What the ones that stay have learned is kept."
  def questions(pid, questions), do: GenServer.call(pid, {:questions, questions})

  @doc "The caller is sent what happens, until it ends."
  def subscribe(pid), do: GenServer.call(pid, :subscribe)

  @doc "How each question did: `asked`, `changed` (its answer changed something), `late`, `ms`."
  def record(pid), do: GenServer.call(pid, :record)

  @doc "Runs `fun` on the state of `:then`: `fun.(state)` gives `{reply, features, state}`, and the features are told as an event."
  def state(pid, fun), do: GenServer.call(pid, {:then, fun})

  @impl true
  def init(opts) do
    Process.flag(:trap_exit, true)

    {:ok,
     %{
       ask: opts[:ask],
       lanes: opts[:lanes],
       budget: opts[:budget_ms],
       deep: opts[:deep],
       then: opts[:then],
       known: %{},
       tree: %{},
       events: %{},
       last: 0,
       seen: %{},
       holds: %{},
       timers: %{},
       running: %{},
       waiting: [],
       again: %{},
       stats: %{},
       subscribers: %{},
       questions: %{},
       filed: %{}
     }
     |> file(opts[:questions])}
  end

  # by feature: the questions that name it, or a part of it, or what it is a part of
  defp file(s, questions) do
    filed =
      for {name, q} <- questions, path <- fields(q), reduce: %{} do
        filed ->
          Enum.reduce(
            prefixes(path),
            filed,
            &Map.update(&2, &1, MapSet.new([name]), fn set -> MapSet.put(set, name) end)
          )
      end

    questions = Map.new(questions, fn {name, q} -> {name, Map.put(q, :fields, fields(q))} end)
    %{s | questions: questions, filed: filed}
  end

  defp fields(q), do: Enum.uniq(named(q["when"]) ++ (q["looks_at"] || []))
  defp named(%{"all" => cs}), do: Enum.flat_map(cs, &named/1)
  defp named(%{"any" => cs}), do: Enum.flat_map(cs, &named/1)
  defp named(%{"not" => c}), do: named(c)
  defp named(%{"field" => path}), do: [path]

  defp prefixes(path), do: path |> String.split(".") |> Enum.scan(&(&2 <> "." <> &1))

  @impl true
  def handle_call({:tell, features, opts}, _from, s) do
    {event, s} = event(s, opts[:budget_ms] || s.budget)
    {:reply, {:ok, event}, s |> told(features, event, 0, nil) |> go()}
  end

  def handle_call(:features, _from, s), do: {:reply, s.known, s}
  def handle_call(:record, _from, s), do: {:reply, s.stats, s}

  def handle_call(:subscribe, {pid, _}, s),
    do: {:reply, :ok, %{s | subscribers: Map.put_new_lazy(s.subscribers, pid, fn -> Process.monitor(pid) end)}}

  def handle_call({:then, fun}, _from, %{then: {module, state}} = s) do
    {reply, features, state} = fun.(state)
    {event, s} = event(%{s | then: {module, state}}, s.budget)
    {:reply, reply, s |> told(features, event, 0, nil) |> go()}
  end

  def handle_call({:questions, questions}, _from, s) do
    check!(questions, s.lanes, s.ask)
    before = s.questions
    s = file(s, questions)
    changed = for {name, q} <- s.questions, before[name] != q, do: name
    left = Enum.uniq(changed ++ (Map.keys(before) -- Map.keys(questions)))
    {event, s} = event(s, s.budget)

    s =
      Enum.reduce(left, s, fn name, s ->
        s = unset(s, name)
        # what an old rule said goes with it
        s =
          if s.holds[name] && before[name]["gives"],
            do: s |> gone(Map.keys(before[name]["gives"]), event, 0, name),
            else: s

        %{
          s
          | holds: Map.delete(s.holds, name),
            seen: Map.delete(s.seen, name),
            waiting: Enum.reject(s.waiting, &(&1.name == name))
        }
      end)

    {:reply, :ok, changed |> Enum.reduce(s, &look(&2, &1, event, 0)) |> go()}
  end

  @impl true
  def handle_info({:for, name, ref}, s) do
    if match?({^ref, _}, s.timers[name]) do
      {event, s} = event(%{s | timers: Map.delete(s.timers, name)}, s.budget)
      {:noreply, s |> wake(name, event, 0) |> go()}
    else
      {:noreply, s}
    end
  end

  def handle_info({:late, ref}, s) do
    case s.running[ref] do
      nil ->
        {:noreply, s}

      job ->
        Process.demonitor(ref, [:flush])
        Process.exit(job.pid, :kill)
        {:noreply, s |> finish(ref, job) |> late(job) |> looked_again(job) |> go()}
    end
  end

  def handle_info({:again, name}, s) do
    if s.questions[name] do
      {event, s} = event(s, s.budget)
      {:noreply, s |> look(name, event, 0) |> go()}
    else
      {:noreply, s}
    end
  end

  def handle_info({:answer, ref, answer}, s) when is_map_key(s.running, ref) do
    job = s.running[ref]
    Process.demonitor(ref, [:flush])
    s = finish(s, ref, job)
    ms = now() - job.began

    s =
      case answer do
        {:ok, %{} = features} ->
          changed? = Enum.any?(features, fn {k, v} -> s.known[k] != v end)

          s =
            s
            |> learn(job.name, ms, changed?)
            |> say(%{
              "what" => "answered",
              "question" => job.name,
              "event" => job.event,
              "features" => features,
              "ms" => ms
            })

          told(s, features, job.event, job.deep + 1, job.name)

        :unknown ->
          s
          |> learn(job.name, ms, false)
          |> say(%{"what" => "unknown", "question" => job.name, "event" => job.event, "ms" => ms})

        _ ->
          s |> learn(job.name, ms, false) |> say(%{"what" => "failed", "question" => job.name, "event" => job.event})
      end

    {:noreply, s |> looked_again(job) |> go()}
  end

  def handle_info({:DOWN, ref, _, pid, _}, s) do
    case s.running[ref] do
      nil ->
        {:noreply, %{s | subscribers: Map.delete(s.subscribers, pid)}}

      job ->
        s = s |> finish(ref, job) |> learn(job.name, now() - job.began, false)

        {:noreply,
         s |> say(%{"what" => "failed", "question" => job.name, "event" => job.event}) |> looked_again(job) |> go()}
    end
  end

  def handle_info(_, s), do: {:noreply, s}

  @impl true
  def terminate(_, s), do: for({_, job} <- s.running, do: Process.exit(job.pid, :kill))

  # what was seen and said stays out of the reports of a crash
  @impl true
  def format_status(status),
    do: Map.new(status, fn {k, v} -> {k, if(k in [:state, :message, :log], do: :left_out, else: v)} end)

  defp event(s, budget),
    do: {s.last + 1, %{s | last: s.last + 1, events: Map.put(s.events, s.last + 1, now() + budget)}}

  defp told(s, features, event, deep, by) do
    {none, some} = Enum.split_with(features, fn {_, v} -> v == nil end)
    s = gone(s, Enum.map(none, &elem(&1, 0)), event, deep, by)
    some = for {k, v} <- some, s.known[k] != v, into: %{}, do: {k, v}

    if some == %{} do
      s
    else
      s = %{
        s
        | known: Map.merge(s.known, some),
          tree: Enum.reduce(some, s.tree, fn {k, v}, t -> put(t, String.split(k, "."), v) end)
      }

      s = say(s, %{"what" => "told", "features" => some, "by" => by, "event" => event})
      s |> heard(some, [], event, deep, by) |> looks(Map.keys(some), event, deep)
    end
  end

  defp gone(s, names, event, deep, by) do
    case Enum.filter(names, &is_map_key(s.known, &1)) do
      [] ->
        s

      names ->
        known = Map.drop(s.known, names)
        s = %{s | known: known, tree: Enum.reduce(known, %{}, fn {k, v}, t -> put(t, String.split(k, "."), v) end)}
        s = say(s, %{"what" => "gone", "features" => names, "by" => by, "event" => event})
        s |> heard(%{}, names, event, deep, by) |> looks(names, event, deep)
    end
  end

  # what adds things up says so at the same depth, and is not told of what it said itself
  defp heard(%{then: nil} = s, _, _, _, _, _), do: s
  defp heard(s, _, _, _, _, :then), do: s

  defp heard(%{then: {module, state}} = s, some, none, event, deep, _by) do
    {features, state} = module.hear(state, some, none, now())
    told(%{s | then: {module, state}}, features, event, deep, :then)
  end

  defp put(tree, [k], v), do: Map.put(tree, k, v)
  defp put(tree, [k | rest], v), do: Map.put(tree, k, put(if(is_map(tree[k]), do: tree[k], else: %{}), rest, v))

  defp looks(s, names, event, deep) do
    names
    |> Enum.flat_map(&prefixes/1)
    |> Enum.reduce(MapSet.new(), &MapSet.union(&2, s.filed[&1] || MapSet.new()))
    |> Enum.reduce(s, &look(&2, &1, event, deep))
  end

  # only what a question names counts as a change to it
  defp look(s, name, event, deep) do
    q = s.questions[name]
    seen = Enum.map(q.fields, &Condition.lookup(s.tree, &1))
    holds = Condition.matches?(s.tree, q["when"])
    held = s.holds[name] || false
    s = %{s | holds: Map.put(s.holds, name, holds)}

    cond do
      not holds ->
        s = %{unset(s, name) | seen: Map.delete(s.seen, name), waiting: Enum.reject(s.waiting, &(&1.name == name))}
        if held && q["gives"], do: gone(s, Map.keys(q["gives"]), event, deep, name), else: s

      s.seen[name] == seen ->
        s

      q["for_ms"] ->
        s = s |> unset(name) |> then(&if(q["gives"], do: gone(&1, Map.keys(q["gives"]), event, deep, name), else: &1))
        ref = make_ref()
        timer = Process.send_after(self(), {:for, name, ref}, q["for_ms"])
        %{s | seen: Map.put(s.seen, name, seen), timers: Map.put(s.timers, name, {ref, timer})}

      true ->
        wake(%{s | seen: Map.put(s.seen, name, seen)}, name, event, deep)
    end
  end

  defp unset(s, name) do
    with {_, timer} <- s.timers[name], do: Process.cancel_timer(timer)
    %{s | timers: Map.delete(s.timers, name)}
  end

  defp wake(s, name, event, deep) do
    q = s.questions[name]
    next = s.again[name]

    cond do
      deep >= s.deep ->
        say(s, %{"what" => "deep", "question" => name, "event" => event})

      q["gives"] ->
        told(s, q["gives"], event, deep + 1, name)

      # asked again when it is done, for it then sees something else
      Enum.any?(s.running, fn {_, job} -> job.name == name end) ->
        s

      next != nil and next > now() ->
        Process.send_after(self(), {:again, name}, next - now())
        %{s | seen: Map.delete(s.seen, name)}

      true ->
        job = %{name: name, event: event, deep: deep, lane: q["lane"]}
        %{s | waiting: [job | Enum.reject(s.waiting, &(&1.name == name))]}
    end
  end

  # what it was asked about may have changed meanwhile
  defp looked_again(s, job) do
    q = s.questions[job.name]

    if q && s.holds[job.name] && Enum.map(q.fields, &Condition.lookup(s.tree, &1)) != job.saw do
      wake(s, job.name, s.last, 0)
    else
      s
    end
  end

  # starts what can start, the most gain for its time first, and says which events are done
  defp go(s) do
    {out, waiting} = Enum.split_with(s.waiting, &(now() + ms(s, &1.name) > left(s, &1.event)))
    s = Enum.reduce(out, %{s | waiting: waiting}, &late(&2, &1))

    s =
      s.waiting
      |> Enum.sort_by(&{-gain(s, &1.name), &1.name})
      |> Enum.reduce(s, fn job, s -> if room?(s, job.lane), do: start(s, job), else: s end)

    busy = MapSet.new(Enum.map(s.waiting, & &1.event) ++ Enum.map(s.running, fn {_, job} -> job.event end))
    {there, done} = Enum.split_with(s.events, fn {event, _} -> event in busy end)
    s = Enum.reduce(Enum.sort(done), s, fn {event, _}, s -> say(s, %{"what" => "settled", "event" => event}) end)
    %{s | events: Map.new(there)}
  end

  defp left(s, event), do: s.events[event] || 0
  defp room?(_, nil), do: true
  defp room?(s, lane), do: Enum.count(s.running, fn {_, job} -> job.lane == lane end) < s.lanes[lane]

  defp ms(s, name), do: get_in(s.stats, [name, "ms"]) || s.questions[name]["cost_ms"] || 100

  # new ones count in full, or they would never show what they are good for
  defp gain(s, name) do
    st = s.stats[name] || %{"asked" => 0, "changed" => 0}
    chance = if st["asked"] < 3, do: 1.0, else: (st["changed"] + 1) / (st["asked"] + 2)
    (s.questions[name]["worth"] || 1) * chance / max(ms(s, name), 1)
  end

  defp start(s, job) do
    {me, ask, known, q, tag} = {self(), s.ask, s.known, Map.delete(s.questions[job.name], :fields), make_ref()}

    {pid, ref} =
      spawn_monitor(fn ->
        receive do
          {^tag, ref} -> send(me, {:answer, ref, ask.(job.name, known, q)})
        end
      end)

    send(pid, {tag, ref})
    timer = Process.send_after(self(), {:late, ref}, max(left(s, job.event) - now(), 1))
    saw = Enum.map(s.questions[job.name].fields, &Condition.lookup(s.tree, &1))
    running = Map.put(s.running, ref, Map.merge(job, %{pid: pid, began: now(), timer: timer, saw: saw}))
    s = %{s | running: running, waiting: Enum.reject(s.waiting, &(&1.name == job.name))}
    say(s, %{"what" => "asked", "question" => job.name, "event" => job.event})
  end

  defp finish(s, ref, job) do
    Process.cancel_timer(job.timer)

    again =
      if every = get_in(s.questions, [job.name, "again_ms"]),
        do: Map.put(s.again, job.name, now() + every),
        else: s.again

    %{s | running: Map.delete(s.running, ref), again: again}
  end

  # it may be asked again for the next event, though nothing it looks at changed
  defp late(s, job) do
    s = stat(s, job.name, &Map.update!(&1, "late", fn n -> n + 1 end))
    say(%{s | seen: Map.delete(s.seen, job.name)}, %{"what" => "late", "question" => job.name, "event" => job.event})
  end

  defp learn(s, name, ms, changed?) do
    stat(s, name, fn st ->
      old = st["ms"] || ms

      %{st | "asked" => st["asked"] + 1, "changed" => st["changed"] + if(changed?, do: 1, else: 0)}
      |> Map.put("ms", round(old + (ms - old) * 0.3))
    end)
  end

  defp stat(s, name, fun),
    do: %{s | stats: Map.put(s.stats, name, fun.(s.stats[name] || %{"asked" => 0, "changed" => 0, "late" => 0}))}

  defp say(s, told) do
    for {pid, _} <- s.subscribers, do: send(pid, {__MODULE__, self(), told})
    s
  end

  defp now, do: System.monotonic_time(:millisecond)
end
