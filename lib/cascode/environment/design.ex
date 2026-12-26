defmodule Cascode.Environment.Design do
  @moduledoc """
  An environment as something to work on: its description and its skills as one JSON value, which is changed, tried on what has
  happened and compared with what runs, before any of it is used.

      {:ok, design} = Design.open(session)
      {:ok, draft} = Design.patch(design, [%{"op" => "add", "path" => "/environment/levels/0/rules/-", "value" => rule}])
      [] = Design.wrong(session, draft)
      Design.compare(design, draft, Session.past(session, 200))
      :ok = Design.save(session, draft)

  A design is `%{"environment" => description, "skills" => %{name => %{"about", "triggers", "fast_path", "decisions"}}}`: the file of
  the environment (`docs/environments.md`), and of each skill what decides (`Cascode.Skill`). A change is a JSON Patch
  (`Cascode.Patch`), whoever makes it, and each place in a design is known by its JSON Pointer. A skill that is not in the level `skills`
  yet is put there, as `skills/NAME`; one that is taken out of `"skills"` leaves the level, and its folder stays.

  Nothing here is live until `save/2`, which only an environment started with `design: true` from a file takes. It writes the file and
  the skills, notes the change in the ledger and starts the environment again with it. If it does not start, all is put back.
  What is right in a skill is for a person to say: calling `save/2` is that person's word that they reviewed it.
  """
  alias Cascode.{Condition, FastPath, Ledger, Patch, Session, Skill}
  alias Cascode.Environment
  alias Cascode.Environment.Agent

  @type t :: map

  @parts ~w(about triggers fast_path decisions)

  ## Opening and changing

  @doc "The design of what runs, with the settings that were set while it ran."
  @spec open(GenServer.server()) :: {:ok, t} | {:error, String.t()}
  def open(session) do
    case Session.environment(session) do
      %Environment{design: %{}} = env -> {:ok, settle(described(env, Session.settings(session)))}
      _ -> {:error, "it is not described as an environment"}
    end
  end

  defp described(env, settings) do
    levels =
      for l <- env.design.described["levels"] || [] do
        if l["level"] == "rules", do: Map.put(l, "rules", settings["rules"] || l["rules"]), else: l
      end

    %{
      "environment" => Map.put(env.design.described, "levels", levels),
      "skills" => for(dir <- dirs(levels), {:ok, s} <- [stored(env, dir)], into: %{}, do: {Path.basename(dir), s})
    }
  end

  defp stored(env, dir) do
    dir = Path.expand(dir, env.design.dir)

    with {:ok, skill} <- Skill.load(dir) do
      found = %{"triggers" => skill.triggers, "fast_path" => skill.fast_path, "decisions" => skill.decisions}
      found = Map.reject(found, fn {_, v} -> v in [nil, %{}] end)
      {:ok, Map.put(found, "about", Skill.about(dir))}
    end
  end

  defp dirs(levels),
    do: Enum.find_value(levels, [], &(is_map(&1) && &1["level"] == "skills" && is_list(&1["dirs"]) && &1["dirs"]))

  @doc "The design after a JSON Patch, or why it cannot be done. It may still be wrong: `wrong/2` says."
  @spec patch(t, [map]) :: {:ok, t} | {:error, String.t()}
  def patch(design, ops) do
    case Patch.apply(design, ops) do
      {:ok, %{"environment" => %{}, "skills" => %{}} = changed} -> {:ok, settle(changed)}
      {:ok, _} -> {:error, "a design is an \"environment\" and its \"skills\", both JSON objects"}
      error -> error
    end
  end

  # the level `skills` names the skills that there are
  defp settle(%{"environment" => %{"levels" => levels} = env, "skills" => skills} = design) when is_list(levels) do
    now = levels |> dirs() |> Enum.filter(&(is_binary(&1) and is_map_key(skills, Path.basename(&1))))

    all =
      now ++ for(name <- Enum.sort(Map.keys(skills)), name not in Enum.map(now, &Path.basename/1), do: "skills/#{name}")

    there? = Enum.any?(levels, &(is_map(&1) and &1["level"] == "skills"))

    levels =
      cond do
        all == [] -> Enum.reject(levels, &(is_map(&1) and &1["level"] == "skills"))
        there? -> for l <- levels, do: if(is_map(l) and l["level"] == "skills", do: Map.put(l, "dirs", all), else: l)
        true -> before_model(levels, %{"level" => "skills", "dirs" => all})
      end

    %{design | "environment" => %{env | "levels" => levels}}
  end

  defp settle(%{"environment" => env, "skills" => skills} = design)
       when skills != %{} and not is_map_key(env, "levels"),
       do: settle(%{design | "environment" => Map.put(env, "levels", [])})

  defp settle(design), do: design

  @doc "The levels with one more, before the model, which comes last."
  def before_model(levels, new) do
    {quick, model} = Enum.split_while(levels, &(not (is_map(&1) and &1["level"] == "model")))
    quick ++ [new] ++ model
  end

  ## What is wrong

  @doc "Each place of a design that is wrong, in words; none when it could run."
  @spec wrong(GenServer.server() | Environment.t(), t) :: [String.t()]
  def wrong(%Environment{} = env, design) do
    skills = design["skills"]
    # a folder that is not there yet would be missed
    there = &File.dir?(Path.expand(&1, env.design.dir))

    levels =
      case design["environment"]["levels"] do
        levels when is_list(levels) ->
          Enum.flat_map(levels, fn
            %{"level" => "skills", "dirs" => dirs} = l when is_list(dirs) ->
              dirs = Enum.filter(dirs, &(is_binary(&1) and there.(&1)))
              if dirs == [], do: [], else: [%{l | "dirs" => dirs}]

            l ->
              [l]
          end)

        other ->
          other
      end

    whole = if levels, do: Map.put(design["environment"], "levels", levels), else: design["environment"]
    unknown = for key <- Map.keys(design) -- ~w(environment skills), do: "#{key}: a design has environment and skills"
    # its pages, its ledger and whoever sends it events know it by its name
    name =
      if design["environment"]["name"] == env.name,
        do: [],
        else: ["name: it is known by this name, and is renamed in its file"]

    unknown ++
      name ++ env.design.check.(whole) ++ Enum.flat_map(skills, fn {name, s} -> skill(env, design, name, s) end)
  end

  def wrong(session, design), do: session |> Session.environment() |> wrong(design)

  defp skill(env, design, name, %{} = s) do
    at = "skills.#{name}"
    dir = dir(env, design, name)
    new? = dir == nil or not File.dir?(dir)

    named =
      for(key <- Map.keys(s) -- @parts, do: "#{at}.#{key}: there is no such key; there are #{Enum.join(@parts, ", ")}")

    about =
      cond do
        not (name =~ ~r/\A[a-z0-9]+(-[a-z0-9]+)*\z/) or String.length(name) > 64 ->
          ["#{at}: a name is small letters, digits and hyphens"]

        new? and not (is_binary(s["about"]) and String.trim(s["about"]) != "" and String.length(s["about"]) <= 1024) ->
          ["#{at}.about: what the skill does and when it is used, in at most 1024 characters"]

        not new? and s["about"] != Skill.about(dir) ->
          ["#{at}.about: this is in the skill's SKILL.md, with the rest of what it says, and is changed there"]

        s["fast_path"] == nil ->
          ["#{at}.fast_path: without rules or a tree it decides nothing"]

        true ->
          []
      end

    try do
      Skill.check!(s["triggers"], s["fast_path"], s["decisions"] || %{})
      named ++ about ++ reach(env, design, at, s)
    rescue
      e in ArgumentError -> named ++ about ++ ["#{at}: #{e.message}"]
      # a value of the wrong sort, where the checks expect another
      _ -> named ++ about ++ ["#{at}: its triggers, fast_path or decisions do not have the right form"]
    end
  end

  defp skill(_, _, name, _), do: ["skills.#{name}: a JSON object"]

  # what it answers must be something to do, and what it asks must have somebody to answer
  defp reach(env, design, at, s) do
    empty =
      for {name, _} <- if(s["fast_path"], do: FastPath.asks(s["fast_path"]), else: []),
          name not in env.design.implementations,
          uniq: true,
          do: "#{at}: nothing fills the decision #{name}; the program that starts the environment gives that"

    actions = design["environment"]["actions"] || %{"reply" => %{"do" => "reply"}}

    empty ++
      for a <- answers(s["fast_path"]), why = Environment.misnamed(actions, a), uniq: true, do: "#{at}: #{why}"
  end

  @doc "Whether what is not the name of an action is the words of a reply."
  def replies?(%{"environment" => %{"actions" => %{} = actions}}),
    do: Enum.any?(actions, fn {_, a} -> is_map(a) and a["do"] == "reply" end)

  def replies?(_), do: true

  defp answers(%{"rules" => rules}), do: Enum.map(rules, & &1["action"])
  defp answers(%{"tree" => node}), do: answers(node)
  defp answers(%{"if" => _, "then" => a, "else" => b}), do: answers(a) ++ answers(b)

  defp answers(%{"ask" => _, "then" => arms, "else" => b}),
    do: Enum.flat_map(Map.values(arms), &answers/1) ++ answers(b)

  defp answers(%{"action" => a}), do: [a]
  defp answers(_), do: []

  defp dir(env, design, name) do
    if dir = Enum.find(dirs(design["environment"]["levels"]), &(is_binary(&1) and Path.basename(&1) == name)),
      do: Path.expand(dir, env.design.dir)
  end

  ## Trying

  @doc """
  The way of an input through a design: `%{path: [pointer], by: level, end: how}`. `path` has each level that was asked, each rule and
  each node of a tree that was looked at, and the answer. `by` is the level where it ended, `nil` when none answers. `end` is

  - `{:answer, action, confidence}`;
  - `:model`, which is not asked;
  - `:none`, when no level knows;
  - `{:unknown, what}`, where it would come to something that was not asked at the time: `"nearest"`, or a decision's name.

  `tried` is what the levels said as it happened (a decision's, or a preview's): what was taught, and what a decision said, cannot be known
  from a design.
  """
  @spec trace(t, map, [map]) :: %{path: [String.t()], by: String.t() | nil, end: term}
  def trace(design, input, tried \\ []) do
    said = %{tier: Map.new(tried, &{&1["tier"], &1}), asked: asked(tried)}
    levels = Enum.with_index(design["environment"]["levels"] || [])

    {path, by, last} =
      Enum.reduce_while(levels, {[], nil, :none}, fn {l, i}, {path, _, _} ->
        at = Patch.pointer(["environment", "levels", i])

        case level(l, at, design, input, said) do
          {way, :next} -> {:cont, {path ++ [at | way], nil, :none}}
          {way, last} -> {:halt, {path ++ [at | way], l["level"], last}}
        end
      end)

    %{path: path, by: by, end: last}
  end

  # a decision has it beside the level, a preview in what the level went by
  defp asked(tried) do
    for t <- tried, a <- t["asked"] || get_in(t, ["by", "asked"]) || [], into: %{}, do: {a["name"], a["said"]}
  end

  defp level(%{"level" => "rules", "rules" => rules}, at, _, input, _), do: rules(rules, at <> "/rules", input)
  defp level(%{"level" => "model"}, _, _, _, _), do: {[], :model}
  defp level(%{"level" => "cache"}, _, _, _, said), do: as_it_was(said.tier["exact_cache"], "cache")
  defp level(%{"level" => "nearest"}, _, _, _, said), do: as_it_was(said.tier["nearest_case"], "nearest")

  defp level(%{"level" => "decider"}, _, _, _, said), do: as_it_was(said.tier["decider"], "decider")

  defp level(%{"level" => "skills"}, _, design, input, said) do
    skills = skills(design)
    {looked, applying} = applying(skills, input)

    case applying do
      [{name, s}] ->
        {way, last} = decides(s["fast_path"], Patch.pointer(["skills", name, "fast_path"]), input, said.asked)
        {looked ++ way, last}

      # two at one priority: neither decides
      _ ->
        {looked, :next}
    end
  end

  defp level(_, _, _, _, _), do: {[], :next}

  defp as_it_was(nil, "cache"), do: {[], :next}
  defp as_it_was(nil, level), do: {[], {:unknown, level}}
  defp as_it_was(%{"action" => a} = said, _) when is_binary(a), do: {[], {:answer, a, said["confidence"]}}
  defp as_it_was(_, _), do: {[], :next}

  @doc "The skills that decide, in the order in which they are looked at: the highest priority first."
  def skills(design) do
    design["skills"]
    |> Enum.filter(fn {_, s} -> is_map(s["triggers"]) and is_map(s["fast_path"]) end)
    |> Enum.sort_by(fn {name, s} -> {-(s["triggers"]["priority"] || 0), name} end)
  end

  # those of the highest priority that apply, and what was looked at until they were found
  defp applying(skills, input) do
    all = Enum.filter(skills, fn {_, s} -> applies?(s["triggers"], input) end)
    top = with [{_, s} | _] <- all, do: s["triggers"]["priority"] || 0
    found = Enum.filter(all, fn {_, s} -> (s["triggers"]["priority"] || 0) == top end)
    last = with [_ | _] <- found, do: found |> List.last() |> elem(0)
    names = Enum.map(skills, &elem(&1, 0))
    looked = if found == [], do: names, else: Enum.take(names, Enum.find_index(names, &(&1 == last)) + 1)
    {for(name <- looked, do: Patch.pointer(["skills", name, "triggers"])), found}
  end

  defp applies?(t, input) do
    Condition.matches?(input, t["on"]) and Condition.matches?(input, t["when"] || %{"all" => []}) and
      not Enum.any?(t["unless"] || [], &Condition.matches?(input, &1))
  end

  defp decides(%{"rules" => rules}, at, input, _), do: rules(rules, at <> "/rules", input)
  defp decides(%{"tree" => node}, at, input, asked), do: walk(node, at <> "/tree", input, asked, [])

  defp rules(rules, at, input) do
    case Enum.find_index(rules, &Condition.matches?(input, &1["when"])) do
      nil ->
        {for(i <- 0..(length(rules) - 1)//1, do: "#{at}/#{i}"), :next}

      found ->
        rule = Enum.at(rules, found)
        {for(i <- 0..found, do: "#{at}/#{i}") ++ ["#{at}/#{found}/action"], answer(rule)}
    end
  end

  defp walk(%{"if" => c} = n, at, input, asked, way) do
    side = if Condition.matches?(input, c), do: "then", else: "else"
    walk(n[side], "#{at}/#{side}", input, asked, [at | way])
  end

  defp walk(%{"ask" => name, "then" => arms} = n, at, input, asked, way) do
    case asked do
      %{^name => said} when is_map_key(arms, said) ->
        walk(arms[said], at <> Patch.pointer(["then", said]), input, asked, [at | way])

      %{^name => _} ->
        walk(n["else"], at <> "/else", input, asked, [at | way])

      _ ->
        {Enum.reverse([at | way]), {:unknown, name}}
    end
  end

  defp walk(%{"abstain" => true}, at, _, _, way), do: {Enum.reverse([at | way]), :next}
  defp walk(n, at, _, _, way), do: {Enum.reverse([at | way]), answer(n)}

  defp answer(n), do: {:answer, n["action"], Map.get(n, "confidence", 1.0)}

  @doc """
  What a draft would have made of what has happened (`Cascode.Session.past/2`), beside what runs now:

  - `of`, how many there were; `counts`, how many went through each place; `levels`, how many ended at each level (`nil`: at none);
  - `other`, those that would go otherwise, newest first, each with the `past`, `now` and `then` (`trace/3`).
  """
  def compare(design, draft, past) do
    both =
      for p <- past, do: {p, trace(design, p["input"], p["tried"] || []), trace(draft, p["input"], p["tried"] || [])}

    %{
      of: length(past),
      counts: both |> Enum.flat_map(fn {_, _, t} -> t.path end) |> Enum.frequencies(),
      levels: Enum.frequencies_by(both, fn {_, _, t} -> t.by end),
      other: for({p, a, b} <- both, outcome(a) != outcome(b), do: %{past: p, now: a, then: b})
    }
  end

  # how sure it is, is no other outcome
  defp outcome(%{end: {:answer, action, _}}), do: {:answer, action}
  defp outcome(%{end: last}), do: last

  @doc """
  What differs between two designs, each `%{what, name, how, was, is, reach}`: `what` is `:setting`, `:sense`, `:action`, `:level`,
  `:rule`, `:model`, `:helper`, `:skill` or `:order`; `how` is `:added`, `:removed` or `:changed`. `reach` says whether it changes what the loop may
  sense, do or reach, which is for a person to look at twice.
  """
  def changes(before, draft) do
    a = before["environment"]
    b = draft["environment"]
    {la, lb} = {levels(a), levels(b)}
    {ma, mb} = {model(la), model(lb)}

    rules =
      for {how, rules} <- List.myers_difference(la["rules"]["rules"] || [], lb["rules"]["rules"] || []),
          how != :eq,
          r <- rules,
          do: one(:rule, nil, if(how == :ins, do: nil, else: r), if(how == :ins, do: r), false)

    order = &for(l <- &1["levels"] || [], do: l["level"])
    both = Enum.filter(order.(a), &(&1 in order.(b)))

    List.flatten([
      each(:setting, Map.drop(a, ~w(senses actions levels)), Map.drop(b, ~w(senses actions levels)), &(&1 == "chain")),
      each(:sense, a["senses"], b["senses"], fn _ -> true end),
      each(:action, a["actions"], b["actions"], fn _ -> true end),
      each(:level, Map.drop(la, ~w(rules skills)), Map.drop(lb, ~w(rules skills)), &(&1 == "model")),
      if(both != Enum.filter(order.(b), &(&1 in both)), do: one(:order, nil, order.(a), order.(b), false), else: []),
      rules,
      each(:skill, before["skills"], draft["skills"], fn _ -> false end),
      if(ma && mb,
        do: each(:model, Map.delete(ma, "agents"), Map.delete(mb, "agents"), &(&1 not in Agent.live())),
        else: []
      ),
      if(ma && mb, do: each(:helper, ma["agents"], mb["agents"], fn _ -> true end), else: [])
    ])
  end

  # the levels by name; the model's own keys are told one by one
  defp levels(env), do: for(%{"level" => name} = l <- env["levels"] || [], into: %{}, do: {name, l})
  defp model(levels), do: levels["model"]

  defp each(what, a, b, reach) do
    {a, b} = {a || %{}, b || %{}}

    for name <- Enum.uniq(Enum.sort(Map.keys(a)) ++ Enum.sort(Map.keys(b))),
        a[name] != b[name],
        # both have a model: its keys say what is different
        not (what == :level and name == "model" and a[name] != nil and b[name] != nil),
        do: one(what, name, a[name], b[name], reach.(name))
  end

  defp one(what, name, was, is, reach) do
    how = if was == nil, do: :added, else: if(is == nil, do: :removed, else: :changed)
    %{what: what, name: name, how: how, was: was, is: is, reach: reach}
  end

  ## Using it

  @doc "Whether `save/2` would take a design, or why not."
  def open?(%Environment{design: %{file: nil}}), do: {:error, "its description was given by a program, not by a file"}

  def open?(%Environment{design: %{open: false}}),
    do: {:error, "it was not started with design: true"}

  def open?(%Environment{design: %{}}), do: :ok
  def open?(_), do: {:error, "it is not described as an environment"}

  @doc """
  Writes a design to the environment's file and its skills, and starts the environment again with it. What it was working on is broken
  off. `{:ok, :running}`, or `{:ok, :saved}` when nothing here can start it again, so that it is used from its next start on.
  """
  @spec save(GenServer.server(), t) :: {:ok, :running | :saved} | {:error, String.t()}
  def save(session, design) do
    env = Session.environment(session)

    with :ok <- open?(env),
         [] <- wrong(env, design),
         {:ok, old} <- File.read(env.design.file),
         :ok <-
           if(sum(old) == env.design.sum, do: :ok, else: {:error, "the file has changed since the environment started"}) do
      now = described(env, Session.settings(session))
      skills = for {name, s} <- design["skills"], s != now["skills"][name], do: {name, s}
      whole = supervisor(env, session)

      write = [fn -> file(env, design, old) end | Enum.map(skills, &fn -> write(env, design, &1) end)]

      with {:ok, undo} <- written(write),
           # what cannot start is found while what runs still does
           :ok <- env.design.try.() |> put_back(undo) do
        note(session, env, design["environment"], Map.new(skills))
        start(whole, undo)
      end
    else
      [_ | _] = wrong -> {:error, Enum.join(wrong, "; ")}
      {:error, why} when is_atom(why) -> {:error, "#{env.design.file}: #{:file.format_error(why)}"}
      error -> error
    end
  end

  # each writes something and returns what puts it back. When one cannot, those before it are put back
  defp written(all) do
    Enum.reduce_while(all, {:ok, []}, fn write, {:ok, undo} ->
      try do
        {:cont, {:ok, [write.() | undo]}}
      rescue
        e in File.Error ->
          Enum.each(undo, & &1.())
          {:halt, {:error, "it could not be written, and all is as it was: #{Exception.message(e)}"}}
      end
    end)
  end

  defp put_back(:ok, _), do: :ok

  defp put_back({:error, why}, undo) do
    Enum.each(undo, & &1.())
    {:error, "it would not start, and all is as it was: #{why}"}
  end

  defp file(env, design, old) do
    File.write!(env.design.file, text(design["environment"], old))
    fn -> File.write!(env.design.file, old) end
  end

  # what was set of these while it ran would lie over what is now written
  defp note(session, env, description, skills) do
    was = env.design.described
    model = &(&1["levels"] |> List.wrap() |> Enum.find(fn l -> l["level"] == "model" end))

    names =
      for {name, true} <- [
            {"rules", true},
            {"senses", was["senses"] != description["senses"]},
            {"agent", model.(was) != model.(description)},
            {"interrupt", was["interrupt"] != description["interrupt"]},
            {"messages", was["messages"] != description["messages"]}
          ],
          is_map_key(Session.chosen(session), name),
          do: name

    if names != [], do: Session.reset(session, names)
    entry = %{"kind" => "design", "was" => env.version, "environment" => description, "skills" => skills}
    {:ok, _, _} = Ledger.append(Session.loop(session).ledger, entry)
  end

  # writes one skill, and returns what puts it back
  defp write(env, design, {name, s}) do
    dir = dir(env, design, name)
    own = Path.join(dir, "system1")
    new? = not File.dir?(dir)

    files =
      for {key, file} <- [
            {"triggers", "triggers.json"},
            {"fast_path", "fast_path.json"},
            {"decisions", "decisions.json"}
          ],
          do: {key, Path.join(own, file)}

    old = for file <- [Path.join(own, "manifest.json") | Enum.map(files, &elem(&1, 1))], do: {file, File.read(file)}

    undo = fn ->
      if new?,
        do: File.rm_rf(dir),
        else:
          for(
            {file, was} <- old,
            do: with({:ok, bytes} <- was, do: File.write(file, bytes), else: (_ -> File.rm(file)))
          )
    end

    try do
      File.mkdir_p!(own)
      if new?, do: File.write!(Path.join(dir, "SKILL.md"), Skill.words(name, s["about"]))

      for {key, file} <- files do
        if s[key] in [nil, %{}], do: File.rm(file), else: File.write!(file, text(s[key]))
      end

      Skill.pin(dir)
      undo
    rescue
      e in File.Error ->
        undo.()
        reraise e, __STACKTRACE__
    end
  end

  defp start(nil, _), do: {:ok, :saved}

  defp start({:child, above, id}, undo) do
    again = fn -> with(:ok <- Supervisor.terminate_child(above, id), do: Supervisor.restart_child(above, id)) end

    case again.() do
      {:error, why} ->
        Enum.each(undo, & &1.())
        Supervisor.restart_child(above, id)
        {:error, "it did not start, and all is as it was: #{reason(why)}"}

      _ ->
        {:ok, :running}
    end
  end

  # its supervisor starts it again by itself
  defp start({:stop, own, session}, undo) do
    was = GenServer.whereis(session)
    Supervisor.stop(own, :shutdown)

    if another?(session, was, 200) do
      {:ok, :running}
    else
      Enum.each(undo, & &1.())
      {:error, "it did not start in 10 s, and what was written is taken back"}
    end
  end

  defp another?(_, _, 0), do: false

  defp another?(session, was, tries) do
    if GenServer.whereis(session) in [nil, was] do
      Process.sleep(50)
      another?(session, was, tries - 1)
    else
      true
    end
  end

  defp reason({:shutdown, {:failed_to_start_child, _, why}}), do: reason(why)
  defp reason(why) when is_binary(why), do: why
  # what is in a reason may hold what a program gave
  defp reason(_), do: "a part of it failed"

  # how it is started again: by the supervisor over it, when there is one that has it as a child for good
  defp supervisor(%{design: %{whole: nil}}, _), do: nil

  defp supervisor(%{design: %{whole: whole}}, session) do
    pid = GenServer.whereis(session)
    {own, over} = if whole == :all, do: {hd(ancestors(pid)), tl(ancestors(pid))}, else: {pid, ancestors(pid)}

    with [above | _] <- over,
         {:supervisor, _, _} <- :proc_lib.initial_call(above),
         {id, _, _, _} <- Enum.find(Supervisor.which_children(above), &(elem(&1, 1) == own)) do
      if id == :undefined, do: {:stop, own, session}, else: {:child, above, id}
    else
      _ -> nil
    end
  end

  defp ancestors(pid) do
    with {:dictionary, all} <- Process.info(pid, :dictionary),
         do: for(a <- all[:"$ancestors"] || [], a = GenServer.whereis(a), do: a),
         else: (_ -> [])
  end

  @doc false
  def sum(text), do: :crypto.hash(:sha256, text)

  ## As a text

  @keys ~w(name title about version from do level url path every_ms at days type types on when unless priority all any not field exists eq ne in gt lt
    matches if ask then else action confidence question input output senses actions levels interrupt messages chain)
  @wide 112

  @doc "A JSON value as a person would write it: short things on one line, and the keys in the order of `like`, a text it was before."
  def text(value, like \\ "") do
    seen = for [_, key] <- Regex.scan(~r/"((?:[^"\\]|\\.)*)"\s*:/, like), uniq: true, do: key
    rank = (seen ++ @keys) |> Enum.uniq() |> Enum.with_index() |> Map.new()
    IO.iodata_to_binary([lines(value, "", 0, rank), "\n"])
  end

  # `used` is what is before it on its line
  defp lines(value, pad, used, rank) do
    flat = flat(value, rank)

    whole = value in [%{}, []] or not holds?(value)
    # what the whole is made of stands in lines of its own, however short
    part =
      String.length(pad) == 2 and Enum.any?(if(is_map(value), do: Map.values(value), else: List.wrap(value)), &holds?/1)

    if whole or (not part and String.length(pad) + used + String.length(flat) <= @wide),
      do: flat,
      else: long(value, pad, rank)
  end

  defp holds?(value), do: is_map(value) or is_list(value)

  defp long(value, pad, rank) do
    inner = pad <> "  "

    {open, close, all} =
      if is_map(value) do
        {"{", "}",
         for(
           {k, v} <- sorted(value, rank),
           key = Cascode.JSON.encode!(k) <> ": ",
           do: [key, lines(v, inner, String.length(key), rank)]
         )}
      else
        {"[", "]", for(v <- value, do: lines(v, inner, 0, rank))}
      end

    [open, "\n", all |> Enum.map(&[inner, &1]) |> Enum.intersperse(",\n"), "\n", pad, close]
  end

  defp flat(%{} = map, rank),
    do:
      "{" <>
        Enum.map_join(sorted(map, rank), ", ", fn {k, v} -> "#{Cascode.JSON.encode!(k)}: #{flat(v, rank)}" end) <> "}"

  defp flat(list, rank) when is_list(list), do: "[" <> Enum.map_join(list, ", ", &flat(&1, rank)) <> "]"
  defp flat(value, _), do: Cascode.JSON.encode!(value)

  defp sorted(map, rank), do: Enum.sort_by(map, fn {k, _} -> {rank[k] || map_size(rank), k} end)
end
