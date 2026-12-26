defmodule Cascode.Process do
  @moduledoc """
  A skill as a flow of steps: `system1/process.json`, checked and run (`s1-specs/skill-standard.md` has the format).

      {:ok, skill} = Cascode.Skill.load("skills/propose-change")
      Cascode.Process.run(skill, %{"repository" => "shop", "problem" => "..."},
        tools: %{"run_checks" => fn %{"repository" => r} -> {:ok, "12 tests, 0 failures"} end},
        implementations: %{"belongs-here" => [run: {MyModel, :ask, []}, by: "v1"]},
        write: fn task, input -> {:ok, text} end,
        person: fn question, input -> "yes" end)

  It returns

  - `{:end, %{"end" => name, "output" => map, "done" => [record]}}`;
  - `{:escalate, %{"why" => text, "step" => name, "data" => map, "done" => [record]}}`: what was known and done so far, for
    System 2 or a person to go on from. It holds what the input held, so it may go only where the input may;
  - `{:error, {:stale, reasons}}`, when the skill's files are not the reviewed ones.

  A process asks nobody by itself. All that acts, answers or writes is given: `:tools`, functions of the arguments that return
  `{:ok, value}` or `{:error, text}`; `:implementations`, as for `Cascode.Tier.Skills`; `:write`, given the task and its input,
  returning the same; `:person`, given the question and what to show, returning `"yes"` or `"no"`. A crash of one is an error of
  its step. A tool has to end by itself: there is no time limit here. What nothing carries out raises `ArgumentError` before the first step.

  No run is without an end: `faults/2` refuses a way round that no `loopMaximum` bounds, and after `:most` steps (100) it escalates.
  """

  alias Cascode.{Decision, Skill}

  # what each sort of step must have and may have
  @sorts %{
    "serviceTask" => {~w(undoable next), ~w(input output error)},
    "businessRuleTask" => {~w(next), ~w(not_sure)},
    "write" => {~w(output next), ~w(input error)},
    "userTask" => {~w(input next), []},
    "endEvent" => {[], ~w(output)},
    "escalationEvent" => {[], []}
  }
  @last ~w(endEvent escalationEvent)
  @loop ~w(loopMaximum used_up)
  @name ~r/\A[a-z][a-z0-9_-]*\z/

  ## The check

  @doc "Raises `ArgumentError`, with every fault, unless `process` is right. `decisions` is the content of `decisions.json`."
  def check!(process, decisions) do
    case faults(process, decisions) do
      [] -> :ok
      faults -> raise ArgumentError, "process.json: " <> Enum.join(faults, "; ")
    end
  end

  @doc "What is wrong with `process`, each with the step it is in; `[]` when nothing is."
  @spec faults(term, map) :: [String.t()]
  def faults(%{"input" => input, "start" => start, "steps" => %{} = steps} = p, decisions)
      when map_size(p) == 3 and map_size(steps) > 0 do
    own = Enum.flat_map(Enum.sort(steps), fn {name, step} -> step(name, step, steps, decisions) end)

    head =
      [
        names?(input) || "input: a list of names",
        is_map_key(steps, start) || "start: there is no step #{inspect(start)}"
      ]
      |> Enum.filter(&is_binary/1)

    # the ways through it can be followed only when each step is right by itself
    if head ++ own == [], do: ways(p, decisions), else: head ++ own
  end

  def faults(_, _), do: ["it has input (a list of names), start (a step's name) and steps, by name, and nothing else"]

  defp step(name, %{} = step, steps, decisions) do
    at = &"#{name}: #{&1}"

    case Map.keys(step) |> Enum.filter(&is_map_key(@sorts, &1)) do
      [sort] ->
        {must, may} = @sorts[sort]
        loop = if sort in @last, do: [], else: @loop
        keys = Map.keys(step) -- [sort]

        missing = for k <- must -- keys, do: at.("it needs #{k}")
        other = for k <- keys -- (must ++ may ++ loop), do: at.("a #{sort} has no #{k}")

        to =
          for {_, way, to} <- edges(name, step),
              not is_map_key(steps, to),
              do: at.("#{way}: there is no step #{inspect(to)}")

        values = for {k, v} <- step, why = value(sort, k, v, decisions), is_binary(why), do: at.(why)
        alone = if step["used_up"] && !step["loopMaximum"], do: [at.("used_up is for a loopMaximum")], else: []
        name = if name?(name), do: [], else: [at.("a name has small letters, digits, _ and -")]
        name ++ missing ++ other ++ to ++ values ++ alone

      _ ->
        [at.("it is one of #{@sorts |> Map.keys() |> Enum.join(", ")}")]
    end
  end

  defp step(name, _, _, _), do: ["#{name}: a step is an object"]

  # true, or what is wrong with it
  defp value("serviceTask", "input", v, _), do: (is_map(v) and names?(Map.values(v))) || "input: data by argument"
  defp value(_, "input", v, _), do: names?(v) || "input: a list of names"
  defp value("endEvent", "output", v, _), do: names?(v) || "output: a list of names"
  defp value(_, "output", v, _), do: name?(v) || "output: a name, other than error"
  defp value(_, "undoable", v, _), do: is_boolean(v) || "undoable: true or false"
  defp value(_, "loopMaximum", v, _), do: (is_integer(v) and v > 0) || "loopMaximum: a whole number above 0"

  defp value("userTask", "next", v, _),
    do: (is_map(v) and Enum.sort(Map.keys(v)) == ~w(no yes)) || "next: a step for yes and one for no"

  defp value("businessRuleTask", "next", v, _), do: is_map(v) || "next: a step for each answer"
  defp value(_, "next", v, _), do: is_binary(v) || "next: a step's name"

  defp value("businessRuleTask", "businessRuleTask", v, decisions),
    do: is_map_key(decisions, v) || "decisions.json does not hold #{inspect(v)}"

  defp value(sort, sort, v, _), do: (is_binary(v) and v != "") || "#{sort}: a text"
  defp value(_, _, _, _), do: true

  defp name?(v), do: is_binary(v) and v != "error" and v =~ @name
  defp names?(v), do: is_list(v) and Enum.all?(v, &(&1 == "error" or name?(&1)))

  # `{from, way, to}`; a way that is not there escalates
  defp edges(name, step) do
    next =
      case step["next"] do
        %{} = by -> for {said, to} <- by, do: {name, said, to}
        nil -> []
        to -> [{name, "next", to}]
      end

    next ++ for way <- ~w(error not_sure used_up), to = step[way], do: {name, way, to}
  end

  defp ways(%{"input" => input, "start" => start, "steps" => steps}, decisions) do
    edges = Enum.flat_map(steps, fn {name, step} -> edges(name, step) end)

    answers =
      for {name, %{"businessRuleTask" => d, "next" => next}} <- Enum.sort(steps),
          said = decisions[d]["allowedAnswers"] do
        for(v <- said -- Map.keys(next), do: "#{name}: no step for the answer #{v}") ++
          for v <- Map.keys(next) -- said, do: "#{name}: #{d} never says #{v}"
      end

    reached = reach([start], edges, MapSet.new())
    lost = for name <- Enum.sort(Map.keys(steps)), name not in reached, do: "#{name}: nothing leads to it"

    # once a step was taken as often as it may be, only its used_up leads on
    rest = Enum.filter(edges, fn {from, way, _} -> steps[from]["loopMaximum"] == nil or way == "used_up" end)

    round =
      for name <- Enum.sort(Map.keys(steps)),
          name in reach(for({^name, _, to} <- rest, do: to), rest, MapSet.new()),
          do: "#{name}: a way leads back to it that no loopMaximum ends"

    List.flatten(answers) ++
      lost ++ round ++ unasked(start, steps, edges) ++ unknown(input, start, steps, edges, decisions)
  end

  defp reach([], _, seen), do: seen

  defp reach([name | more], edges, seen) do
    if name in seen,
      do: reach(more, edges, seen),
      else: reach(for({^name, _, to} <- edges, do: to) ++ more, edges, MapSet.put(seen, name))
  end

  # what cannot be undone comes right after a person's yes, given to all that it is done with
  defp unasked(start, steps, edges) do
    for {name, %{"undoable" => false} = step} <- Enum.sort(steps) do
      if(name == start, do: ["#{name}: it cannot be undone, so a person's yes comes before it"], else: []) ++
        for {from, way, ^name} <- edges do
          hidden = Map.values(step["input"] || %{}) -- (steps[from]["input"] |> List.wrap())

          cond do
            not (is_map_key(steps[from], "userTask") and way == "yes") ->
              "#{name}: it cannot be undone, and #{from} leads to it without a person's yes"

            hidden != [] ->
              "#{from}: the person is not shown #{Enum.join(hidden, ", ")}, which #{name} takes"

            true ->
              []
          end
        end
    end
    |> List.flatten()
  end

  # what a step takes must be there on every way to it: a step's output is, after its `next`; `error` always
  defp unknown(input, start, steps, edges, decisions) do
    all = MapSet.new(input ++ ["error"] ++ for({_, %{"output" => o}} when is_binary(o) <- steps, do: o))

    there =
      settle(
        Map.new(steps, fn {n, _} -> {n, if(n == start, do: MapSet.new(["error" | input]), else: all)} end),
        steps,
        edges
      )

    for {name, step} <- Enum.sort(steps), what <- takes(step, decisions), what not in there[name], uniq: true do
      "#{name}: #{what} is not there on every way to it"
    end
  end

  defp settle(there, steps, edges) do
    next =
      Enum.reduce(edges, there, fn {from, way, to}, acc ->
        got = if way == "next" and is_binary(steps[from]["output"]), do: [steps[from]["output"]], else: []
        Map.update!(acc, to, &MapSet.intersection(&1, MapSet.union(acc[from], MapSet.new(got))))
      end)

    if next == there, do: there, else: settle(next, steps, edges)
  end

  defp takes(%{"serviceTask" => _} = s, _), do: Map.values(s["input"] || %{})
  defp takes(%{"businessRuleTask" => d}, all), do: for(path <- all[d]["input"], do: path |> String.split(".") |> hd())
  defp takes(%{"endEvent" => _} = s, _), do: s["output"] || []
  defp takes(s, _), do: s["input"] || []

  ## The run

  @doc "Runs the process of `skill` on `input`, a map of its data by name. The options and what it returns are above."
  @spec run(Skill.t(), map, keyword) :: {:end, map} | {:escalate, map} | {:error, {:stale, [String.t()]}}
  def run(%Skill{process: %{} = process} = skill, input, opts) do
    with {:ok, skill} <- Skill.live(skill) do
      by = ready!(process, skill.decisions, opts)
      data = input |> Map.take(process["input"]) |> Map.put("error", nil)
      st = %{steps: process["steps"], by: by, data: data, done: [], taken: %{}, left: Keyword.get(opts, :most, 100)}

      case process["input"] -- Map.keys(input) do
        [] -> go(process["start"], st)
        missing -> escalate(process["start"], "the input has no #{Enum.join(missing, ", ")}", st)
      end
    end
  end

  # everything that a step needs is there before the first is taken
  defp ready!(process, decisions, opts) do
    {tools, given} = {opts[:tools] || %{}, opts[:implementations] || %{}}
    steps = Map.values(process["steps"])
    asked = for %{"businessRuleTask" => d} <- steps, uniq: true, do: d

    lacking =
      for(%{"serviceTask" => t} <- steps, not is_function(tools[t], 1), do: "the tool #{t}") ++
        for(d <- asked, not is_map_key(given, d), do: "what answers #{d}") ++
        for {sort, key} <- [{"write", :write}, {"userTask", :person}],
            Enum.any?(steps, &is_map_key(&1, sort)) and not is_function(opts[key], 2),
            do: "#{inspect(key)}, a function of two arguments"

    lacking == [] || raise ArgumentError, "the process lacks #{lacking |> Enum.uniq() |> Enum.join(", ")}"

    %{
      tools: tools,
      ask: Map.new(asked, &{&1, Decision.new!(&1, decisions[&1], given[&1])}),
      write: opts[:write],
      person: opts[:person]
    }
  end

  defp go(name, %{left: 0} = st), do: escalate(name, "it took as many steps as it may", st)

  defp go(name, st) do
    step = st.steps[name]
    taken = Map.get(st.taken, name, 0)

    if taken == step["loopMaximum"] do
      follow(name, step["used_up"], "#{name} was taken #{taken} times, as often as it may be", st)
    else
      take(step, name, %{st | taken: Map.put(st.taken, name, taken + 1), left: st.left - 1})
    end
  end

  defp take(%{"endEvent" => how} = step, name, st) do
    st = done(st, name, %{"end" => how})
    {:end, %{"end" => how, "output" => Map.take(st.data, step["output"] || []), "done" => Enum.reverse(st.done)}}
  end

  defp take(%{"escalationEvent" => why}, name, st), do: escalate(name, why, st)

  defp take(%{"serviceTask" => tool} = step, name, st) do
    given = Map.new(step["input"] || %{}, fn {argument, from} -> {argument, st.data[from]} end)
    acted(call(fn -> st.by.tools[tool].(given) end), step, name, %{"tool" => tool, "input" => given}, st)
  end

  defp take(%{"write" => task} = step, name, st) do
    given = Map.take(st.data, step["input"] || [])

    call(fn -> st.by.write.(task, given) end)
    |> case do
      {:ok, text} when not is_binary(text) -> {:error, "what was written is not a text"}
      other -> other
    end
    |> acted(step, name, %{}, st)
  end

  defp take(%{"businessRuleTask" => decision} = step, name, st) do
    {said, record} = Decision.ask(st.by.ask[decision], st.data)
    st = done(st, name, %{"asked" => record})
    if said, do: go(step["next"][said], st), else: follow(name, step["not_sure"], "#{decision} is not sure", st)
  end

  defp take(%{"userTask" => question} = step, name, st) do
    case call(fn -> {:ok, st.by.person.(question, Map.take(st.data, step["input"]))} end) do
      {:ok, said} when said in ~w(yes no) -> go(step["next"][said], done(st, name, %{"person" => said}))
      other -> escalate(name, "no yes or no from the person", done(st, name, %{"error" => why(other)}))
    end
  end

  defp acted({:ok, value}, step, name, record, st) do
    st = if step["output"], do: put_in(st.data[step["output"]], value), else: st
    go(step["next"], done(st, name, Map.put(record, "output", value)))
  end

  defp acted(failed, step, name, record, st) do
    why = why(failed)
    st = done(put_in(st.data["error"], why), name, Map.put(record, "error", why))
    follow(name, step["error"], "#{name} failed: #{why}", st)
  end

  defp why({:error, why}) when is_binary(why), do: why
  defp why({:error, why}), do: inspect(why)
  defp why({:ok, _}), do: "it said something else"
  defp why(_), do: "it returned neither {:ok, value} nor {:error, text}"

  # a way that the process does not have leads to someone stronger
  defp follow(name, nil, why, st), do: escalate(name, why, st)
  defp follow(_, to, _, st), do: go(to, st)

  defp escalate(name, why, st),
    do: {:escalate, %{"why" => why, "step" => name, "data" => st.data, "done" => Enum.reverse(st.done)}}

  defp done(st, name, record), do: %{st | done: [Map.put(record, "step", name) | st.done]}

  defp call(fun) do
    fun.()
  catch
    kind, e -> {:error, "it crashed: " <> String.slice(Exception.format_banner(kind, e), 0, 200)}
  end
end
