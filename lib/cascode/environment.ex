defmodule Cascode.Environment do
  @moduledoc """
  An environment, described in one place: what a loop senses, what it may do, what it forgets and which levels answer. The
  description is data, a JSON file or the same map in Elixir, and `docs/environments.md` shows how to write one.

      {:ok, _} = Cascode.Environment.start_link(from: "environments/watch.json")
      session = Cascode.Environment.session("watch")
      Cascode.Session.event(session, %{"type" => "disk", "source" => "monitor", "data" => %{"used" => 0.97}})

  It starts a `Cascode.Session` with a ledger of its own, a process for each source, and one that does what was decided
  (`Cascode.Environment.Actions`), under one supervisor. Several run beside each other. A description that is not right
  starts nothing, and the error names each place in it. To run the parts under another supervisor, take `children/1`.

  Options:

  - `:from` (required), the file's path or the map;
  - `:ledger`, the ledger's path (default `var/NAME.jsonl`);
  - `:name`, the session's name (default `session/1` of the environment's name).

  What cannot be data is given here, under the name that the description uses:

  - `:tools`, a list of `%{name:, run:}`, as System 2's `:catalog` has them: `run` takes the arguments and returns
    `{:ok, text}` or `{:error, text}`. An action's `"tool"` names one, and so may `"tools"` of the level `model`, when it has
    all that an entry of the catalog has;
  - `:models`, `%{name => options}` of `Cascode.Tier.System2`, or a function that returns them, for `"options"` of the level
    `model` or of one of its helpers. What the description says goes over them;
  - `:embed`, `%{name => {module, function, args}}`, for the `"embed"` of the level `nearest`;
  - `:deciders`, `%{name => function}`, for the `"decider"` of the level `decider` (`Cascode.Tier.Decider`);
  - `:implementations`, what fills the decisions of the level `skills` (`Cascode.Tier.Skills`);
  - `:design`, `true` when what is written here may be changed from the pages (`Cascode.Environment.Design`), what it may do and reach
    included. Only for a file, which must be writable;
  - `:designer`, options of `Cascode.Tier.System2` for the model that helps with that (`Cascode.Environment.Designer`), or a function that returns
    them; the environment's own model unless given;
  - `:version`, a text that goes before the description's own version, for what else shapes the answers;
  - `:hooks`, the loop's hooks, and `:session`, more options of `Cascode.Session`, such as `:now`.
  """
  use Supervisor
  alias Cascode.{Event, FastPath, Session, Skill, Source, Tier}
  alias Cascode.Environment.{Actions, Agent, Fields}

  @enforce_keys [:name]
  @derive {Inspect, except: [:salt, :design]}
  defstruct [
    :name,
    :title,
    :about,
    :version,
    :salt,
    :dir,
    senses: %{},
    actions: %{},
    levels: [],
    settings: %{},
    chain: 3,
    # what `Cascode.Environment.Design` needs to work on it
    design: nil
  ]

  @type t :: %__MODULE__{}

  @top ~w(name title about senses actions levels interrupt messages chain)
  # the keys that every source may have, and those of each sort
  @sense ~w(from about on age_ms limit forget digest class untrusted)
  @sorts %{
    "person" => [],
    "post" => ~w(types),
    "timer" => ~w(every_ms at days type data),
    "file" => ~w(path every_ms text matches),
    "web" => ~w(url every_ms text timeout_ms),
    "graph" => ~w(url key wants text actions),
    "actions" => []
  }
  @does %{
    "reply" => [],
    "nothing" => [],
    "tool" => ~w(tool arguments),
    "http" => ~w(url method key body timeout_ms)
  }
  @levels %{
    "cache" => [],
    "rules" => ~w(rules),
    "nearest" => ~w(embed k agree min_similarity),
    "skills" => ~w(dirs),
    "decider" => ~w(decider),
    "model" => Agent.keys()
  }
  @methods ~w(GET POST PUT PATCH DELETE)
  @limit %{"count" => 60, "ms" => 60_000}
  @day 86_400_000

  # what an event may have beside its data. CloudEvents lets it have more; one that a level or System 2 would heed
  # ("private", "class", "untrusted", "text") must not come from outside
  @attributes ~w(specversion id source type time subject data datacontenttype dataschema)
  # an event is a few facts, not the thing itself
  @most 65_536

  ## Starting it

  def start_link(opts) do
    with {:ok, env} <- load(opts),
         # all of it is under one supervisor, so all of it can be started again
         env = put_in(env.design.whole, :all),
         {:ok, children} <- children([{:env, env} | opts]),
         do: Supervisor.start_link(__MODULE__, children)
  end

  def child_spec(opts),
    do: %{id: {__MODULE__, opts[:name] || opts[:from]}, start: {__MODULE__, :start_link, [opts]}, type: :supervisor}

  # what comes after the session finds it by name, and starts again with it
  @impl true
  def init(children), do: Supervisor.init(children, strategy: :rest_for_one)

  @doc "The name that an environment's session has, unless it was given another."
  def session(name), do: {:global, {__MODULE__, node(), name}}

  @doc "The processes of an environment, in the order they start, for a supervisor of your own (`:rest_for_one`)."
  @spec children(keyword) :: {:ok, [Supervisor.child_spec()]} | {:error, String.t()}
  def children(opts) do
    with {:ok, env} <- if(opts[:env], do: {:ok, opts[:env]}, else: load(opts)) do
      ledger = opts[:ledger] || "var/#{env.name}.jsonl"
      server = opts[:name] || session(env.name)

      if own = Enum.find_value(env.senses, fn {name, s} -> s["path"] && inside?(ledger, s["path"]) && name end) do
        {:error,
         "environment #{env.name}: senses.#{own}.path: it holds the environment's own ledger, which would feed itself"}
      else
        # one child specification for each, so that what is given as functions stays functions
        {:ok,
         [
           Supervisor.child_spec({Session, [name: server] ++ session(env, ledger, opts)}, id: :session),
           {Actions, [session: server, env: env, tools: opts[:tools] || []]}
         ] ++
           Enum.flat_map(env.senses, &source(&1, server, ledger))}
      end
    end
  end

  defp session(env, ledger, opts) do
    agent = level(env, "model")

    loop = fn ->
      hooks = Agent.hooks(agent || %{}) ++ (opts[:hooks] || [])
      [ledger_path: ledger, version: version(env, opts), tiers: tiers(env, opts), hooks: hooks]
    end

    Keyword.merge(Agent.session(agent) ++ (opts[:session] || []), loop: loop, environment: env, input: input(env))
  end

  defp version(env, opts), do: if(opts[:version], do: "#{opts[:version]}-#{env.version}", else: env.version)

  @doc """
  The options of `Cascode.Session` for an environment that is only a conversation, for a session that something else starts and watches. It takes the options
  of an environment. Call it each time the session is started, so that one that is started again has what its file says then
  (`Cascode.Environment.Design.save/2` relies on that). There is no process for a source or an action here, so a
  description with any but a person's messages and a reply is refused.
  """
  @spec conversation(keyword) :: {:ok, keyword} | {:error, String.t()}
  def conversation(opts) do
    opts = Keyword.put(opts, :only, :conversation)

    with {:ok, env} <- load(opts) do
      env = put_in(env.design.whole, :session)
      {:ok, session(env, opts[:ledger] || "var/#{env.name}.jsonl", opts)}
    end
  end

  defp inside?(ledger, path) do
    {ledger, path} = {Path.expand(ledger), Path.expand(path)}
    ledger == path or Path.dirname(ledger) == path
  end

  # how the model is to take what this environment asks it; nothing of an event says so
  defp input(env) do
    case level(env, "model") do
      %{"private" => private} -> %{"private" => private}
      _ -> %{}
    end
  end

  @doc "The level of this sort in the description, or `nil`."
  def level(env, sort), do: Enum.find(env.levels, &(&1["level"] == sort))

  defp source({name, %{"from" => sort} = s}, server, ledger) do
    opts = [session: server, source: name]

    child =
      case sort do
        "timer" ->
          {Source.Timer,
           opts ++
             [every: s["every_ms"], at: s["at"], days: s["days"], type: s["type"]] ++
             if(s["data"], do: [data: s["data"]], else: [])}

        "file" ->
          {Source.Files,
           opts ++ [path: s["path"], every: s["every_ms"], text: s["text"], matches: s["matches"], ledger: ledger]}

        "web" ->
          {Source.Web, opts ++ [url: s["url"], every: s["every_ms"], text: s["text"], timeout: s["timeout_ms"]]}

        "graph" ->
          {Source.Graph, opts ++ graph(s, "#{ledger}.#{:erlang.phash2(name)}.cursor")}

        _ ->
          nil
      end

    if child, do: [Supervisor.child_spec(child, id: {:source, name})], else: []
  end

  # its place in the stream is kept beside the ledger
  defp graph(s, file) do
    key = if name = s["key"], do: [key: fn -> System.fetch_env!(name) end], else: []
    place = with {:ok, cursor} <- File.read(file), do: [after: cursor], else: (_ -> [])
    keep = [on_cursor: fn cursor -> File.write!(file, to_string(cursor)) end]
    [url: s["url"], wants: s["wants"], text: s["text"] || 0, actions: s["actions"] || false] ++ key ++ place ++ keep
  end

  defp tiers(env, opts) do
    for l <- env.levels do
      case l["level"] do
        "cache" ->
          {Tier.ExactCache, []}

        "rules" ->
          {Tier.RuleMatch, rules: l["rules"]}

        "nearest" ->
          own = for k <- ~w(k agree min_similarity)a, v = l[to_string(k)], do: {k, v}
          {Tier.NearestCase, [embed: opts[:embed][l["embed"]]] ++ own}

        "skills" ->
          {Tier.Skills, dirs: l["dirs"], implementations: opts[:implementations] || %{}}

        "decider" ->
          {Tier.Decider, name: l["decider"], run: opts[:deciders][l["decider"]]}

        "model" ->
          {Tier.System2, model(env, l, opts)}
      end
    end
  end

  defp model(env, l, opts) do
    # when there is nothing to do but reply, what it says is the reply; else it must name what is to be done
    names = for {name, %{"do" => what}} <- env.actions, what != "reply", do: name
    choice = if names == [], do: [], else: [actions: Map.keys(env.actions)]
    l |> Agent.options(env.dir, opts) |> Keyword.merge(choice)
  end

  ## Reading a description

  @doc """
  The environment that `:from` describes, with what it leaves out filled in; or one text that names each place that is
  wrong. `:tools`, `:models`, `:embed` and `:deciders` are looked at for the names it uses.
  """
  @spec load(keyword) :: {:ok, t} | {:error, String.t()}
  def load(opts) do
    from = Cascode.Options.fetch!(opts, :from)

    with {:ok, map, dir, text} <- read(from),
         [] <- wrong(map, opts, dir) do
      {:ok, %{build(map, dir) | design: design(map, dir, text, opts)}}
    else
      {:error, why} ->
        {:error, "environment #{from}: #{why}"}

      # the path of a file says more than the name in it
      [_ | _] = all ->
        {:error,
         "environment #{if is_binary(from), do: from, else: from["name"] || "(no name)"}:\n  " <> Enum.join(all, "\n  ")}
    end
  end

  # the options may hold keys, so they are only within functions
  defp design(map, dir, text, opts) do
    %{
      described: map,
      dir: dir,
      file: text && Path.expand(opts[:from]),
      sum: text && __MODULE__.Design.sum(text),
      open: opts[:design] == true,
      whole: nil,
      implementations: Map.keys(opts[:implementations] || %{}),
      check: fn map -> wrong(map, opts, dir) end,
      try: fn -> try_out(opts) end,
      designer: fn -> if is_function(opts[:designer], 0), do: opts[:designer].(), else: opts[:designer] end
    }
  end

  # whether what is in the file now would start, without starting it: what fills a decision is only looked at then
  defp try_out(opts) do
    with {:ok, env} <- load(opts),
         {:ok, loop} <- Cascode.new(ledger_path: :memory, tiers: tiers(env, opts)),
         do: Cascode.Ledger.close(loop.ledger)
  rescue
    e in [ArgumentError, KeyError] -> {:error, Exception.message(e)}
    e -> {:error, "it cannot be used (#{inspect(e.__struct__)})"}
  end

  defp read(%{} = map), do: {:ok, map, File.cwd!(), nil}

  defp read(path) when is_binary(path) do
    with {:ok, text} <- File.read(path), {:ok, map} <- JSON.decode(text) do
      {:ok, map, Path.dirname(Path.expand(path)), text}
    else
      {:error, {:unexpected_end, _}} -> {:error, "the JSON ends too soon"}
      {:error, {_, at}} when is_integer(at) -> {:error, "not JSON: byte #{at + 1} does not belong there"}
      {:error, {_, at, _}} when is_integer(at) -> {:error, "not JSON: byte #{at + 1} does not belong there"}
      {:error, reason} when is_atom(reason) -> {:error, "#{:file.format_error(reason)}"}
      _ -> {:error, "not JSON"}
    end
  end

  defp build(map, dir) do
    senses = Map.new(map["senses"], fn {name, s} -> {name, sense(s, dir)} end)

    map =
      Map.put(
        map,
        "levels",
        for(l <- map["levels"] || [], do: if(l["level"] == "model", do: Agent.filled(l, dir), else: l))
      )

    levels = for l <- map["levels"], do: if(l["dirs"], do: %{l | "dirs" => expand(l["dirs"], dir)}, else: l)
    actions = Map.new(map["actions"] || %{"reply" => %{"do" => "reply"}}, fn {name, a} -> {name, action(a)} end)
    hash = :crypto.hash(:sha256, Cascode.JSON.encode!(map)) |> Base.encode16(case: :lower) |> String.slice(0, 12)
    own = for {name, s} <- senses, s["from"] != "person", into: %{}, do: {name, Map.take(s, ~w(on age_ms limit))}
    settings = Map.merge(%{"senses" => own}, Map.take(map, ~w(interrupt messages)))
    rules = Enum.find_value(levels, &(&1["level"] == "rules" && &1["rules"]))
    agent = Enum.find(levels, &(&1["level"] == "model"))
    settings = if rules, do: Map.put(settings, "rules", rules), else: settings

    %__MODULE__{
      name: map["name"],
      title: map["title"] || map["name"],
      about: map["about"] || "",
      senses: senses,
      actions: actions,
      levels: levels,
      chain: map["chain"] || 3,
      dir: dir,
      settings: if(agent, do: Map.put(settings, "agent", Agent.settings(agent)), else: settings),
      version: "#{map["name"]}-#{hash}"
    }
  end

  defp expand(paths, dir) when is_list(paths), do: Enum.map(paths, &expand(&1, dir))
  defp expand(path, dir), do: Path.expand(path, dir)

  defp sense(s, dir) do
    s = Map.merge(%{"on" => true, "limit" => @limit, "age_ms" => nil, "forget" => [], "digest" => []}, s)

    own =
      case s["from"] do
        "timer" -> %{"type" => "tick"}
        "file" -> %{"every_ms" => 2_000, "text" => 0, "path" => expand(s["path"], dir)}
        "web" -> %{"every_ms" => 30_000, "text" => 0, "timeout_ms" => 10_000}
        _ -> %{}
      end

    s = own |> Map.merge(s) |> Map.merge(Map.take(own, ["path"]))
    Map.put(s, "types", types(s))
  end

  defp action(a) do
    own = if a["do"] == "http", do: %{"method" => "POST", "timeout_ms" => 10_000}, else: %{}
    %{"ask" => false, "limit" => %{"count" => 30, "ms" => 60_000}} |> Map.merge(own) |> Map.merge(a)
  end

  @text %{"type" => "string"}

  # the types that each sort of source sends, with their fields
  defp types(%{"from" => "post", "types" => types}),
    do: Map.new(types, fn {name, t} -> {name, Map.merge(%{"about" => "", "data" => nil}, t)} end)

  defp types(%{"from" => "person"}), do: %{"message" => type("what a person says", %{"text" => @text})}
  defp types(%{"from" => "timer", "type" => type}), do: %{type => %{"about" => "the time has come", "data" => any()}}

  defp types(%{"from" => "file"} = s) do
    file = Map.merge(%{"bytes" => %{"type" => "integer"}}, text(s))

    %{
      "file.line" => type("a line was added to the file", %{"line" => @text}),
      "file.added" => type("a file is there", file),
      "file.changed" => type("a file is not as it was", file),
      "file.removed" => type("a file is gone", %{})
    }
  end

  defp types(%{"from" => "web"} = s) do
    was = %{"was" => %{"type" => "string", "enum" => ~w(unknown up down)}}
    status = %{"status" => %{"type" => "integer"}}
    up = %{"web.up" => type("it answers", was |> Map.merge(status) |> Map.merge(text(s)))}
    down = type("it does not answer, or with an error", was |> Map.merge(status) |> Map.put("error", @text))
    changed = %{"web.changed" => type("it answers with another text", Map.merge(status, text(s)))}
    up |> Map.put("web.down", down) |> Map.merge(if(s["text"] > 0, do: changed, else: %{}))
  end

  defp types(%{"from" => "graph"}) do
    one =
      for what <- ~w(node edge document),
          op <- ~w(added changed removed),
          do: {"graph.#{what}.#{op}", "a #{what} was #{op}"}

    Map.new([{"graph.changes", "many changes at once"} | one], fn {name, about} ->
      {name, %{"about" => about, "data" => any()}}
    end)
  end

  defp types(%{"from" => "actions"}) do
    result = %{"result" => @text}
    %{"action.done" => type("an action was done", result), "action.failed" => type("an action was not done", result)}
  end

  defp type(about, fields), do: %{"about" => about, "data" => %{"type" => "object", "properties" => fields}}
  defp any, do: nil
  defp text(%{"text" => n}) when n > 0, do: %{"text" => @text}
  defp text(_), do: %{}

  ## What is wrong with one

  defp wrong(%{} = map, opts, dir) do
    [
      unknown(map, @top, ""),
      need(
        is_binary(map["name"]) and map["name"] =~ ~r/\A[a-z0-9][a-z0-9-]{0,40}\z/,
        "name: small letters, digits and hyphens"
      ),
      need(map["title"] == nil or is_binary(map["title"]), "title: a text"),
      need(map["about"] == nil or is_binary(map["about"]), "about: a text that says what it is for"),
      need(map["chain"] == nil or map["chain"] in 0..20, "chain: a whole number from 0 to 20"),
      named(map["senses"], "senses", &wrong_sense(&1, &2, &3, dir)),
      if(map["actions"] == nil, do: [], else: named(map["actions"], "actions", &wrong_action(&1, &2, &3, opts))),
      wrong_levels(map["levels"] || [], map, opts, dir),
      if(opts[:only] == :conversation, do: more_than_talk(map), else: []),
      one_of(map, ~w(person actions)),
      with({:error, why} <- Session.check_settings(Map.take(map, ~w(interrupt messages))), do: [why], else: (_ -> []))
    ]
    |> List.flatten()
  end

  defp wrong(_, _, _), do: ["a description is a JSON object"]

  defp more_than_talk(map) do
    of = fn key -> if is_map(map[key]), do: for({name, %{} = one} <- map[key], do: {name, one}), else: [] end

    for(
      {name, s} <- of.("senses"),
      s["from"] != "person",
      do: "senses.#{name}: this one is run as a conversation, with a person's messages only"
    ) ++
      for(
        {name, a} <- of.("actions"),
        a["do"] not in ~w(reply nothing),
        do: "actions.#{name}: this one is run as a conversation, which can only reply"
      )
  end

  defp need(ok?, why), do: if(ok?, do: [], else: [why])

  defp unknown(map, known, at),
    do: for(key <- Map.keys(map) -- known, do: "#{at}#{key}: there is no such key; there are #{Enum.join(known, ", ")}")

  defp named(%{} = all, at, check) when map_size(all) > 0 do
    Enum.flat_map(all, fn
      {name, %{} = one} ->
        need(name != "" and String.length(name) <= 100, "#{at}: a name has 1 to 100 characters") ++
          List.flatten(check.(name, one, "#{at}.#{name}."))

      {name, _} ->
        ["#{at}.#{name}: a JSON object"]
    end)
  end

  defp named(_, at, _), do: ["#{at}: a JSON object with at least one, by name"]

  defp one_of(map, sorts) do
    all = if is_map(map["senses"]), do: Map.values(map["senses"]), else: []

    for sort <- sorts,
        Enum.count(all, &(is_map(&1) and &1["from"] == sort)) > 1,
        do: "senses: only one may be from #{sort}"
  end

  defp wrong_sense(name, %{"from" => sort} = s, at, dir) when is_map_key(@sorts, sort) do
    [
      unknown(s, @sense ++ @sorts[sort], at),
      need(s["on"] in [nil, true, false], at <> "on: true or false"),
      need(s["untrusted"] in [nil, true, false], at <> "untrusted: true when strangers write what is in its events"),
      need(s["age_ms"] == nil or span?(s["age_ms"]), at <> "age_ms: a number of ms, above 0 and at most a day"),
      need(s["limit"] == nil or limit?(s["limit"]), at <> "limit: " <> limit_form()),
      need(s["class"] == nil or is_binary(s["class"]), at <> "class: a text"),
      need(
        s["from"] != "person" or s["class"] == nil,
        at <> "class: a message has none of its own; say it at the level model"
      ),
      need(
        s["every_ms"] == nil or (span?(s["every_ms"]) and s["every_ms"] >= 100),
        at <> "every_ms: a number of ms, from 100"
      ),
      need(s["text"] == nil or s["text"] in 0..20_000, at <> "text: how many characters of it, up to 20000"),
      sort(sort, name, s, at, dir)
    ] ++ forgets(sort, s, at)
  end

  defp wrong_sense(_, _, at, _), do: ["#{at}from: one of #{@sorts |> Map.keys() |> Enum.join(", ")}"]

  defp sort("person", name, s, at, _) do
    own =
      for key <- ~w(on age_ms limit forget digest class untrusted),
          is_map_key(s, key),
          do: "#{at}#{key}: a person's messages are always taken, whole"

    need(name == "person", "#{at}from: a person's messages come from \"person\", so that is its name") ++ own
  end

  defp sort("post", name, s, at, _) do
    need(name != "person", "senses: \"person\" is the name of a person's messages") ++
      named(s["types"], at <> "types", fn _, t, at ->
        [unknown(t, ~w(about data), at), if(t["data"] == nil, do: [], else: object(t["data"], at <> "data"))]
      end)
  end

  defp sort("timer", _, s, at, _) do
    event = if is_binary(s["type"] || "tick"), do: [], else: [at <> "type: a text"]
    days = Source.Timer.days()

    [
      need(s["every_ms"] || s["at"], at <> "every_ms: it is missing, and so is `at`"),
      need(!(s["every_ms"] && s["at"]), at <> "at: either this or every_ms"),
      need(s["at"] == nil or Source.Timer.time(s["at"]) != nil, at <> "at: a time of the day, such as 08:30"),
      need(
        s["days"] == nil or (s["at"] != nil and is_list(s["days"]) and s["days"] != [] and s["days"] -- days == []),
        at <> "days: with `at`, some of #{Enum.join(days, ", ")}"
      ),
      event
    ]
  end

  defp sort("file", _, s, at, dir) do
    matches = s["matches"]

    [
      need(is_binary(s["path"]) and s["path"] != "", at <> "path: the file or folder to follow"),
      need(
        not is_binary(s["path"]) or File.dir?(Path.dirname(Path.expand(s["path"], dir))),
        at <> "path: there is no folder that holds it"
      ),
      need(
        matches == nil or (is_binary(matches) and match?({:ok, _}, Regex.compile(matches, "u"))),
        at <> "matches: a regular expression"
      ),
      need(
        "subject" not in (List.wrap(s["forget"]) ++ List.wrap(s["digest"])),
        at <> "forget: the subject, a file's name, is how the source finds its place"
      )
    ]
  end

  defp sort("web", _, s, at, _),
    do: [
      url(s["url"], at <> "url"),
      need(s["timeout_ms"] == nil or span?(s["timeout_ms"]), at <> "timeout_ms: a number of ms")
    ]

  defp sort("graph", _, s, at, _) do
    [
      url(s["url"], at <> "url"),
      need(
        not is_binary(s["url"]) or not String.starts_with?(s["url"], "https"),
        at <> "url: Graphboard is reached at an http:// address"
      ),
      need(is_list(s["wants"]) and s["wants"] != [], at <> "wants: a list, as Cascode.Source.Graph takes it"),
      need(s["actions"] in [nil, true, false], at <> "actions: true or false"),
      variable(s["key"], at <> "key")
    ]
  end

  defp sort("actions", _, _, _, _), do: []

  defp object(%{"type" => "object"} = schema, at), do: Fields.wrong(schema, at)
  defp object(_, at), do: ["#{at}: a JSON Schema of type object"]

  # a path that no type has would forget nothing, and seem to
  defp forgets(sort, s, at) do
    for key <- ~w(forget digest), is_map_key(s, key) do
      cond do
        not is_list(s[key]) ->
          "#{at}#{key}: a list of fields, such as \"data.user\""

        sort in ~w(person) ->
          []

        true ->
          for path <- s[key],
              not forgettable?(sort, s, path),
              do: "#{at}#{key}: #{inspect(path)} is \"subject\" or a field of a type, such as \"data.user\""
      end
    end
  end

  defp forgettable?(_, _, "subject"), do: true

  defp forgettable?(sort, s, "data." <> rest) do
    path = String.split(rest, ".")

    known =
      if sort == "post",
        do: is_map(s["types"]) && s["types"],
        else: types(Map.merge(%{"text" => 1, "type" => "tick"}, s))

    Enum.any?(known || %{}, fn {_, t} -> is_map(t) and (sort in ~w(timer graph) or Fields.at?(t["data"], path)) end)
  end

  defp forgettable?(_, _, _), do: false

  defp wrong_action(name, %{"do" => what} = a, at, opts) when is_map_key(@does, what) do
    [
      unknown(a, ~w(do about ask limit) ++ @does[what], at),
      need(a["ask"] in [nil, true, false], at <> "ask: true when it waits for a person's yes, or false"),
      need(
        what in ~w(tool http) or a["ask"] in [nil, false],
        at <> "ask: only an http call or a tool can wait for a yes"
      ),
      need(a["limit"] == nil or limit?(a["limit"]), at <> "limit: " <> limit_form()),
      does(what, name, a, at, opts)
    ]
  end

  defp wrong_action(_, _, at, _), do: ["#{at}do: one of #{@does |> Map.keys() |> Enum.join(", ")}"]

  defp does("tool", _, a, at, opts) do
    known = for t <- opts[:tools] || [], do: t.name

    need(
      a["tool"] in known,
      "#{at}tool: there is no tool #{inspect(a["tool"])}; given at the start are #{if known == [], do: "none", else: Enum.join(known, ", ")}"
    ) ++
      need(a["arguments"] == nil or is_map(a["arguments"]), at <> "arguments: a JSON object")
  end

  defp does("http", _, a, at, _) do
    [
      url(a["url"], at <> "url"),
      need(a["method"] in [nil | @methods], at <> "method: one of #{Enum.join(@methods, ", ")}"),
      need(a["body"] == nil or is_map(a["body"]), at <> "body: a JSON object"),
      need(a["timeout_ms"] == nil or span?(a["timeout_ms"]), at <> "timeout_ms: a number of ms"),
      variable(a["key"], at <> "key")
    ]
  end

  defp does(_, _, _, _, _), do: []

  # an address is written out here and nowhere else, so nothing that comes in can choose one
  defp url(url, at) do
    uri = if is_binary(url), do: URI.parse(url), else: %URI{}

    cond do
      uri.scheme not in ~w(http https) or uri.host in [nil, ""] -> ["#{at}: an http:// or https:// address"]
      uri.userinfo != nil -> ["#{at}: no name or password in an address; name a \"key\""]
      true -> []
    end
  end

  defp variable(name, at), do: Agent.variable(name, at)

  defp wrong_levels(levels, map, opts, dir) when is_list(levels) do
    sorts = for l <- levels, is_map(l), do: l["level"]

    each =
      for {l, i} <- Enum.with_index(levels) do
        at = "levels.#{i}."

        if is_map(l) and is_map_key(@levels, l["level"]),
          do: [unknown(l, ~w(level about) ++ @levels[l["level"]], at), level(l["level"], l, at, map, opts, dir)],
          else: "#{at}level: one of #{@levels |> Map.keys() |> Enum.join(", ")}"
      end

    [
      each,
      need(sorts == Enum.uniq(sorts), "levels: each may be there once"),
      need("model" not in sorts or List.last(sorts) == "model", "levels: the model comes last")
    ]
  end

  defp wrong_levels(_, _, _, _), do: ["levels: a list"]

  defp level("cache", _, _, _, _, _), do: []

  defp level("rules", l, at, map, _, _) do
    # of a description that is wrong elsewhere, only what is there can be looked at
    names =
      if is_map(map["actions"]), do: Map.new(map["actions"], fn {k, v} -> {k, if(is_map(v), do: v, else: %{})} end)

    wrong_rules(l["rules"], names || %{"reply" => %{"do" => "reply"}}, at <> "rules")
  end

  defp level("nearest", l, at, _, opts, _),
    do: need(is_map_key(opts[:embed] || %{}, l["embed"]), "#{at}embed: nothing was given at the start under this name")

  defp level("skills", l, at, _, _, dir) do
    if is_list(l["dirs"]) and l["dirs"] != [] and Enum.all?(l["dirs"], &is_binary/1) do
      for d <- l["dirs"], {:error, why} <- [with({:ok, skill} <- Skill.load(expand(d, dir)), do: Skill.live(skill))] do
        "#{at}dirs: #{d}: #{if is_binary(why), do: why, else: "its files have changed since they were reviewed"}"
      end
    else
      ["#{at}dirs: a list of folders"]
    end
  end

  defp level("decider", l, at, _, opts, _),
    do:
      need(
        is_map_key(opts[:deciders] || %{}, l["decider"]),
        "#{at}decider: nothing was given at the start under this name"
      )

  defp level("model", l, at, _, opts, dir), do: Agent.wrong(l, at, opts, dir)

  defp wrong_rules(rules, actions, at) when is_list(rules) and length(rules) <= 200 do
    for {rule, i} <- Enum.with_index(rules) do
      at = "#{at}.#{i}"

      try do
        FastPath.check_rule!(rule)
        if why = misnamed(actions, rule["action"]), do: ["#{at}: #{why}"], else: []
      rescue
        e in ArgumentError -> ["#{at}: #{e.message}"]
        # a value of the wrong sort, where the checks of a rule expect another
        _ -> ["#{at}: not a rule"]
      end
    end
    |> List.flatten()
  end

  defp wrong_rules(_, _, at), do: ["#{at}: a list of at most 200 rules"]

  @doc false
  # what is wrong with what a rule or a skill answers. Where a reply can be given, what is not the name of an action is the words of one
  def misnamed(actions, answer) do
    cond do
      match?(%{"do" => "reply"}, actions[answer]) ->
        "the action #{inspect(answer)} is a reply, so its name alone says nothing: write the words of the reply as the action"

      is_map_key(actions, answer) or Enum.any?(actions, &match?({_, %{"do" => "reply"}}, &1)) ->
        nil

      true ->
        "there is no action #{inspect(answer)}"
    end
  end

  defp span?(ms), do: is_integer(ms) and ms in 1..@day

  defp limit?(%{"count" => n, "ms" => ms} = limit),
    do: map_size(limit) == 2 and is_integer(n) and n in 1..100_000 and span?(ms)

  defp limit?(_), do: false
  defp limit_form, do: ~s({"count": 60, "ms": 60000}, so many in so many ms)

  ## In use

  @doc """
  What the session takes of an event: the event without what is to be forgotten, or why it does not fit. `how` is
  `:posted` for one that came from another program, which may only be of a source `"post"`.
  """
  @spec take(t, map, :posted | :own) :: {:ok, map} | {:error, String.t()}
  def take(%__MODULE__{} = env, %{"source" => source} = event, how) do
    sense = env.senses[source]

    cond do
      sense == nil or (how == :posted and sense["from"] != "post") ->
        open = for {name, %{"from" => "post"}} <- env.senses, do: name
        {:error, "source: this environment takes no events from it. It takes them from: #{Enum.join(open, ", ")}"}

      sense["from"] == "person" ->
        {:error, "source: a person's message is said, not sent as an event"}

      strange = Enum.find(Map.keys(event), &(&1 not in @attributes)) ->
        {:error, "#{strange}: not an attribute that this environment takes"}

      sense["types"][event["type"]] == nil ->
        {:error, "type: from #{source} it takes #{sense["types"] |> Map.keys() |> Enum.join(", ")}"}

      byte_size(Cascode.JSON.encode!(event)) > @most ->
        {:error, "an event is at most #{@most} bytes as JSON. Send where the thing is and what was made of it"}

      not (event["subject"] == nil or is_binary(event["subject"])) ->
        {:error, "subject: not a text"}

      born(event) == nil ->
        {:error, "time: not a time, such as 2026-01-31T12:00:00Z"}

      true ->
        with nil <- misfit(event, sense["types"][event["type"]]["data"]),
             do: {:ok, event |> forget(env, sense) |> class(sense) |> untrusted(sense)}
    end
  end

  defp misfit(event, schema) do
    data = event["data"]

    why =
      cond do
        media?(data) -> "data: pictures and sound stay out. Send where it is and what was made of it"
        schema == nil and data != nil and not is_map(data) -> "data: not an object"
        schema == nil -> nil
        data == nil -> if schema["required"] in [nil, []], do: nil, else: "data: missing"
        true -> data |> Fields.misfits(schema, "data") |> Enum.take(5) |> Enum.join("; ") |> then(&if(&1 != "", do: &1))
      end

    if why, do: {:error, why}
  end

  defp media?(text) when is_binary(text), do: text =~ ~r/\A\s*data:[^,]{0,200};base64,/i
  defp media?(%{} = map), do: Enum.any?(map, fn {_, v} -> media?(v) end)
  defp media?(list) when is_list(list), do: Enum.any?(list, &media?/1)
  defp media?(_), do: false

  # before anything is written: no level sees it either, since what a level decides on is written with the decision
  defp forget(event, env, sense) do
    event = Enum.reduce(sense["forget"], event, &change(&2, String.split(&1, "."), fn _ -> :gone end))
    Enum.reduce(sense["digest"], event, &change(&2, String.split(&1, "."), fn v -> digest(env.salt, v) end))
  end

  defp change(map, [name], fun) when is_map(map) and is_map_key(map, name) do
    case fun.(map[name]) do
      :gone -> Map.delete(map, name)
      value -> Map.put(map, name, value)
    end
  end

  defp change(map, [name | rest], fun) when is_map(map) and is_map_key(map, name) and rest != [],
    do: Map.update!(map, name, &change(&1, rest, fun))

  defp change(other, _, _), do: other

  # keyed, so that a value of which there are few, such as a name, cannot be found by trying them all
  defp digest(salt, value) do
    text = if is_binary(value), do: value, else: Cascode.JSON.encode!(value)
    "digest:" <> (:crypto.mac(:hmac, :sha256, salt || "", text) |> Base.encode16(case: :lower) |> String.slice(0, 16))
  end

  defp class(event, %{"class" => class}), do: Map.put(event, "class", class)
  defp class(event, _), do: event

  # said by the description, as the class is, and never by the sender
  defp untrusted(event, %{"untrusted" => true}), do: Map.put(event, "untrusted", true)
  defp untrusted(event, _), do: event

  @doc "The environment with what its digests are keyed by, kept beside the ledger, so that a value is known again."
  def open(%__MODULE__{} = env, ledger) do
    if Enum.any?(env.senses, fn {_, s} -> s["digest"] != [] end),
      do: %{env | salt: salt(if(ledger == :memory, do: :memory, else: ledger <> ".salt"))},
      else: env
  end

  # what is not kept needs none that lasts
  defp salt(:memory), do: :crypto.strong_rand_bytes(32)

  defp salt(path) do
    with {:error, :enoent} <- File.read(path) do
      salt = :crypto.strong_rand_bytes(32)
      File.mkdir_p!(Path.dirname(path))
      File.touch!(path)
      File.chmod!(path, 0o600)
      File.write!(path, salt)
      salt
    else
      {:ok, salt} -> salt
    end
  end

  @doc "When an event happened, in ms since 1970: by its own time, or now when it says none; `nil` when that is no time."
  def born(event) do
    case event["time"] do
      nil ->
        System.os_time(:millisecond)

      time when is_binary(time) ->
        with({:ok, at, _} <- DateTime.from_iso8601(time), do: DateTime.to_unix(at, :millisecond), else: (_ -> nil))

      _ ->
        nil
    end
  end

  @doc "Whether there is a person in it, who writes messages."
  def person?(%__MODULE__{senses: senses}), do: Enum.any?(senses, fn {_, s} -> s["from"] == "person" end)

  @doc "The name of the source that is the environment's own actions, or `nil`."
  def own_actions(%__MODULE__{senses: senses}),
    do: Enum.find_value(senses, fn {name, s} -> s["from"] == "actions" && name end)

  @doc """
  What a decision's action means here: its description in `"actions"`; for one that is not there, the reply, whose words it
  is, or `nil` when no reply can be given.
  """
  def action(%__MODULE__{actions: actions}, name) do
    actions[name] || Enum.find_value(actions, fn {_, a} -> a["do"] == "reply" && a end)
  end

  @doc """
  Settings that a person changes while it runs, beside the session's own: `"senses"`, for each source whether it is `"on"`,
  its `"limit"` and its `"age_ms"`; `"rules"`; and `"agent"`, how the model goes about its work (`Cascode.Environment.Agent`).
  Or why they are not right. What an environment may do, where to, what it forgets and what waits for a yes are not among them.
  """
  def check_settings(%__MODULE__{} = env, given) do
    senses = Map.get(given, "senses", %{})

    why =
      cond do
        not is_map(senses) ->
          ["senses: a JSON object, by the source's name"]

        true ->
          Enum.flat_map(senses, fn {name, s} -> List.flatten(wrong_change(env.senses[name], s, "senses.#{name}")) end)
      end

    rules =
      cond do
        not is_map_key(given, "rules") -> []
        level(env, "rules") == nil -> ["rules: this environment has no level for them"]
        true -> wrong_rules(given["rules"], env.actions, "rules")
      end

    agent = if is_map_key(given, "agent"), do: Agent.wrong_change(level(env, "model"), given["agent"]), else: []

    case why ++ rules ++ agent do
      [] -> :ok
      all -> {:error, Enum.join(all, "; ")}
    end
  end

  defp wrong_change(nil, _, at), do: ["#{at}: there is no such source"]
  defp wrong_change(%{"from" => "person"}, _, at), do: ["#{at}: a person's messages are always taken"]

  defp wrong_change(_, %{} = s, at) do
    [
      for(
        key <- Map.keys(s) -- ~w(on age_ms limit),
        do: "#{at}.#{key}: this is changed in the description, not while it runs"
      ),
      need(not is_map_key(s, "on") or is_boolean(s["on"]), at <> ".on: true or false"),
      need(
        s["age_ms"] == nil or span?(s["age_ms"]),
        at <> ".age_ms: a number of ms, above 0 and at most a day, or null"
      ),
      need(not is_map_key(s, "limit") or limit?(s["limit"]), at <> ".limit: " <> limit_form())
    ]
  end

  defp wrong_change(_, _, at), do: ["#{at}: a JSON object"]

  @doc "An event from this environment itself, as `Cascode.Event.new/4`."
  def acted(%__MODULE__{} = env, name, ok?, result) do
    result = if result in [nil, ""], do: %{}, else: %{"result" => result}

    Event.new(if(ok?, do: "action.done", else: "action.failed"), own_actions(env) || "actions", result, %{
      "subject" => name
    })
  end
end
