defmodule Cascode.Environment.Agent do
  @moduledoc """
  The agent of an environment, as its level `model` describes it: the model and its prompt, the files and the memory it has, the tools of
  other servers, its helpers, and its caps. `docs/environments.md` has the keys. This turns them into the options of
  `Cascode.Tier.System2`, which checks them once more, and into those of the session.

  What it may reach (addresses, keys, files, memory, tools, which helpers there are, what waits for a yes) is changed in the description
  only. How it goes about it is a setting too, `"agent"` of `Cascode.Session.configure/2`: `live/0` names the keys, for the agent and for
  each of its `"agents"`, and a helper can be turned off. With `"recipes"`, what is set goes over the recipe of the level's `"class"`; an
  event with another class, or a helper that was given one, keeps to its recipe.
  """
  alias Cascode.System2.{Graphboard, MCP, Remote, Run, Think}

  # what the agent and each of its helpers may have, with what System 2 calls it
  @caps %{
    "steps" => :steps,
    "tokens" => :tokens,
    "time_ms" => :time,
    "result_chars" => :result_chars,
    "remind_chars" => :remind_chars,
    "exchange_chars" => :exchange_chars
  }
  @shared ~w(options model prompt prompt_file thinking think_tokens tools files memory skills context_chars) ++
            Map.keys(@caps)
  @top ~w(gateway key private_key local think_models private recipes class profile servers agents ask exchanges today guard)
  @helper ~w(about in_place remote untrusted)

  @live ~w(prompt thinking think_tokens steps tokens time_ms result_chars)
  @memory ~w(from url key board boards name recall remind note keep untrusted)
  @plain ~w(read recall note delegate ledger file_gap find_tools use_tool)
  @denied ~w(.env .git .ssh)
  @most 100_000

  @doc "The keys of the level `model`."
  def keys, do: @shared ++ @top

  @doc "The keys that are settings too."
  def live, do: @live

  ## Reading it

  @doc "The level with what its files say in place (each `prompt_file`, `recipes`), so that it is part of the description and of its version."
  def filled(level, dir) do
    level = level |> words(dir) |> recipes(dir)

    if is_map(level["agents"]),
      do: %{level | "agents" => Map.new(level["agents"], fn {name, a} -> {name, words(a, dir)} end)},
      else: level
  end

  defp words(%{"prompt_file" => file} = a, dir),
    do: a |> Map.delete("prompt_file") |> Map.put("prompt", file |> Path.expand(dir) |> File.read!() |> String.trim())

  defp words(a, _), do: a

  defp recipes(%{"recipes" => file} = l, dir) when is_binary(file),
    do: %{l | "recipes" => file |> Path.expand(dir) |> File.read!() |> JSON.decode!()}

  defp recipes(l, _), do: l

  @doc "What of a level is a setting: `live/0` of the agent, and of each helper, with whether it is `\"on\"`."
  def settings(level) do
    helpers =
      for {name, a} <- level["agents"] || %{}, into: %{}, do: {name, a |> Map.take(@live) |> Map.put("on", true)}

    level |> Map.take(@live) |> Map.put("agents", helpers)
  end

  ## What is wrong with it

  @doc "Each place of a level `model` that is wrong, in words. `at` begins them; `opts` are those of `Cascode.Environment`."
  def wrong(l, at, opts, dir) do
    served = served(l)

    shape =
      [
        shared(l, at, opts, dir),
        need(
          l["options"] != nil or (is_binary(l["gateway"]) and (is_binary(l["model"]) or l["recipes"] != nil)),
          "#{at}gateway: it needs a gateway and a model, or options"
        ),
        need(
          l["gateway"] == nil or match?("http://" <> _, l["gateway"]),
          "#{at}gateway: an http:// address that ends in /v1"
        ),
        need(l["private"] in [nil, true, false], "#{at}private: true or false"),
        need(l["today"] in [nil, true, false], "#{at}today: true or false"),
        need(
          l["guard"] in [nil, true, false],
          "#{at}guard: false so that nothing is asked for having read strangers' text"
        ),
        need(l["key"] == nil or l["private_key"] != nil, "#{at}private_key: beside a key, the one for private tasks"),
        need(l["local"] == nil or texts?(l["local"]), "#{at}local: a list of providers, such as [\"local-llm\"]"),
        need(
          l["think_models"] == nil or texts?(l["think_models"]),
          "#{at}think_models: a list of the models or providers that take a limit on thinking"
        ),
        need(l["exchanges"] == nil or whole?(l["exchanges"]), "#{at}exchanges: a whole number above 0"),
        for(k <- ~w(class profile), l[k] != nil, not is_binary(l[k]), do: "#{at}#{k}: a text"),
        recipe_file(l["recipes"], at <> "recipes", dir),
        variable(l["key"], at <> "key"),
        variable(l["private_key"], at <> "private_key"),
        each(l["servers"], at <> "servers", &server/3),
        each(l["agents"], at <> "agents", fn name, a, at -> helper(name, a, at, l, opts, dir) end),
        tools(l, at, l, opts),
        for(
          name <- served -- Enum.flat_map([l | helpers(l)], &if(texts?(&1["tools"]), do: &1["tools"], else: [])),
          do: "#{at}servers: nothing has the tool #{name}; name it in the tools of the agent or of a helper"
        ),
        need(l["ask"] == nil or texts?(l["ask"]), "#{at}ask: a list of the tools whose calls wait for a person's yes"),
        for(
          name <- if(texts?(l["ask"]), do: l["ask"], else: []),
          name not in @plain and name not in served and given(opts, name) == nil,
          do: "#{at}ask: there is no tool #{name}"
        )
      ]
      |> List.flatten()

    # what only the whole can say, such as that what sends may have nothing else
    if shape == [], do: whole(l, at, opts, dir), else: shape
  end

  defp whole(l, at, opts, dir) do
    Run.options!(options(filled(l, dir), dir, opts))
    []
  rescue
    e in [ArgumentError, KeyError] -> ["#{String.trim_trailing(at, ".")}: #{Exception.message(e)}"]
    # a value that a recipe's file or the program gave; it may hold a key, so it is not shown
    e -> ["#{String.trim_trailing(at, ".")}: it cannot be used (#{inspect(e.__struct__)})"]
  end

  defp shared(a, at, opts, dir) do
    [
      need(
        a["options"] == nil or is_map_key(opts[:models] || %{}, a["options"]),
        "#{at}options: nothing was given at the start under this name"
      ),
      for(k <- ~w(model thinking), a[k] != nil, not text?(a[k]), do: "#{at}#{k}: a text"),
      limit(a["think_tokens"], at),
      need(a["prompt"] == nil or prompt?(a["prompt"]), "#{at}prompt: a text of at most #{@most} characters"),
      need(a["prompt"] == nil or a["prompt_file"] == nil, "#{at}prompt: either this or prompt_file"),
      file(a["prompt_file"], at <> "prompt_file", dir),
      for(
        k <- ["context_chars" | Map.keys(@caps)],
        a[k] != nil,
        not whole?(a[k]),
        do: "#{at}#{k}: a whole number above 0"
      ),
      folder(a["skills"], at <> "skills", dir),
      files(a["files"], at <> "files.", dir),
      memory(a["memory"], at <> "memory.")
    ]
  end

  defp limit(limit, at), do: if(why = Think.wrong(limit), do: ["#{at}think_tokens: #{why}"], else: [])

  defp helper(name, a, at, l, opts, dir) do
    in_place = for k <- ~w(model thinking remote), a["in_place"] == true, a[k] != nil, do: k

    [
      unknown(a, @shared ++ @helper, at),
      need(name =~ ~r/\A[a-z0-9][a-z0-9_-]{0,63}\z/, "#{at}: a name is small letters, digits, _ and -"),
      need(text?(a["about"]), "#{at}about: what it is for, by which the agent knows when to use it"),
      need(a["in_place"] in [nil, true, false], "#{at}in_place: true or false"),
      need(a["untrusted"] in [nil, true, false], "#{at}untrusted: " <> strangers()),
      need(in_place == [], "#{at}in_place: it has the model of the agent, so it takes no #{Enum.join(in_place, ", ")}"),
      shared(a, at, opts, dir),
      remote(a["remote"], at <> "remote."),
      need(
        a["memory"] == nil or is_map(l["memory"]),
        "#{at}memory: the agent has none, whose address and board it would take"
      ),
      if(is_map(a["memory"]), do: unknown(a["memory"], ~w(boards recall remind), at <> "memory."), else: []),
      tools(a, at, l, opts)
    ]
  end

  defp tools(a, at, l, opts) do
    known = @plain ++ served(l)

    cond do
      a["tools"] == nil ->
        []

      not texts?(a["tools"]) ->
        ["#{at}tools: a list of names"]

      true ->
        for name <- a["tools"], name not in known do
          case given(opts, name) do
            nil ->
              "#{at}tools: there is no tool #{name}; there are #{Enum.join(known, ", ")}, and those given at the start"

            %{description: _, parameters: _, for: _} ->
              []

            _ ->
              "#{at}tools: #{name} was given at the start without a description, parameters and for, which a model needs"
          end
        end
    end
  end

  defp files(nil, _, _), do: []

  defp files(%{} = f, at, dir) do
    [
      unknown(f, ~w(path denied places each open untrusted), at),
      if(f["path"] == nil, do: ["#{at}path: the folder that it may read"], else: folder(f["path"], at <> "path", dir)),
      need(f["denied"] == nil or texts?(f["denied"]), "#{at}denied: a list of names that it may not read"),
      need(f["open"] in [nil, true, false], "#{at}open: true when nothing in it is private"),
      need(f["untrusted"] in [nil, true, false], "#{at}untrusted: " <> strangers()),
      for(k <- ~w(places each), f[k] != nil, not whole?(f[k]), do: "#{at}#{k}: a whole number above 0")
    ]
  end

  defp files(_, at, _), do: ["#{String.trim_trailing(at, ".")}: a JSON object with a path"]

  defp memory(nil, _), do: []

  defp memory(%{} = m, at) do
    [
      unknown(m, @memory, at),
      need(m["from"] in [nil, "graph"], "#{at}from: graph, a Graphboard"),
      # a helper's has none, since it takes the agent's
      if(m["from"] == nil,
        do: need(m["url"] == nil, "#{at}from: graph, a Graphboard"),
        else: [
          need(address?(m["url"]), "#{at}url: an http:// or https:// address"),
          need(text?(m["board"]), "#{at}board: the board where what was said is kept")
        ]
      ),
      variable(m["key"], at <> "key"),
      need(m["name"] == nil or text?(m["name"]), "#{at}name: a text"),
      need(m["boards"] == nil or texts?(m["boards"]), "#{at}boards: a list of boards to look in"),
      need(m["note"] in [nil, true, false], "#{at}note: true or false"),
      need(m["untrusted"] in [nil, true, false], "#{at}untrusted: " <> strangers()),
      for(
        k <- ~w(recall remind),
        m[k] != nil,
        not (is_integer(m[k]) and m[k] in 0..100),
        do: "#{at}#{k}: how many passages, 0 for none"
      ),
      keep(m["keep"], at <> "keep")
    ]
  end

  defp memory(_, at), do: ["#{String.trim_trailing(at, ".")}: a JSON object"]

  defp keep(k, _) when k in [nil, true, false], do: []

  defp keep(%{} = k, at) do
    [
      unknown(k, ~w(idle_ms said_chars person), at <> "."),
      for(n <- ~w(idle_ms said_chars), k[n] != nil, not whole?(k[n]), do: "#{at}.#{n}: a whole number above 0"),
      need(k["person"] == nil or text?(k["person"]), "#{at}.person: a text")
    ]
  end

  defp keep(_, at), do: ["#{at}: true, or a JSON object"]

  defp remote(nil, _), do: []

  defp remote(%{} = r, at) do
    [
      unknown(r, ~w(socket cwd for), at),
      need(text?(r["socket"]), "#{at}socket: the path of the socket where the agent is reached"),
      need(text?(r["cwd"]), "#{at}cwd: the folder there that it works in"),
      need(for?(r["for"]), "#{at}for: " <> for_form())
    ]
  end

  defp remote(_, at), do: ["#{String.trim_trailing(at, ".")}: a JSON object"]

  defp server(_name, s, at) do
    [
      unknown(s, ~w(about url key timeout_ms tools), at),
      need(address?(s["url"]), "#{at}url: the http:// or https:// address of an MCP server"),
      need(s["timeout_ms"] == nil or whole?(s["timeout_ms"]), "#{at}timeout_ms: a whole number above 0"),
      variable(s["key"], at <> "key"),
      each(s["tools"] || :none, at <> "tools", fn name, t, at ->
        [
          unknown(t, ~w(as about input example always sends for untrusted acts), at),
          need(name =~ ~r/\A[a-zA-Z0-9_-]{1,64}\z/, "#{at}: a name is letters, digits, _ and -"),
          need(name not in @plain, "#{at}: the name is that of a tool of Cascode's own"),
          need(text?(t["about"]), "#{at}about: what the tool does, in words for the model"),
          need(match?(%{"type" => "object"}, t["input"]), "#{at}input: the JSON Schema of its arguments, an object"),
          need(t["as"] == nil or (text?(t["as"]) and t["as"] =~ ~r/\A[!-~]+\z/), "#{at}as: the server's name for it"),
          for(k <- ~w(example always), t[k] != nil, not is_map(t[k]), do: "#{at}#{k}: a JSON object"),
          need(t["sends"] in [nil, true, false], "#{at}sends: true when what it is given leaves this machine"),
          need(t["untrusted"] in [nil, true, false], "#{at}untrusted: " <> strangers()),
          need(t["acts"] in [nil, true, false], "#{at}acts: true when it changes or sends something"),
          need(for?(t["for"]), "#{at}for: " <> for_form())
        ]
      end)
    ]
  end

  defp each(nil, _, _), do: []

  defp each(%{} = all, at, check) when map_size(all) > 0 do
    for {name, one} <- all,
        do: if(is_map(one), do: check.(name, one, "#{at}.#{name}."), else: "#{at}.#{name}: a JSON object")
  end

  defp each(_, at, _), do: ["#{at}: a JSON object with at least one, by name"]

  defp file(nil, _, _), do: []

  defp file(path, at, dir) when is_binary(path) do
    case File.read(Path.expand(path, dir)) do
      {:ok, text} -> need(prompt?(text), "#{at}: a text of at most #{@most} characters")
      {:error, why} -> ["#{at}: #{path}: #{:file.format_error(why)}"]
    end
  end

  defp file(_, at, _), do: ["#{at}: the path of a file"]

  defp recipe_file(path, at, dir) when is_binary(path) do
    with {:ok, text} <- File.read(Path.expand(path, dir)), {:ok, %{}} <- JSON.decode(text) do
      []
    else
      {:error, why} when is_atom(why) -> ["#{at}: #{path}: #{:file.format_error(why)}"]
      _ -> ["#{at}: #{path}: this is not a JSON object"]
    end
  end

  defp recipe_file(table, at, _),
    do: need(table == nil or is_map(table), "#{at}: the path of a file, or what is in one")

  defp folder(nil, _, _), do: []

  defp folder(path, at, dir),
    do: need(is_binary(path) and File.dir?(Path.expand(path, dir)), "#{at}: the path of a folder that is there")

  @doc false
  def variable(nil, _), do: []

  def variable(name, at) do
    cond do
      # what stands there may be the key itself, so it is not shown
      not (is_binary(name) and name =~ ~r/\A[A-Z_][A-Z0-9_]*\z/) ->
        ["#{at}: the name of an environment variable, never the key itself"]

      System.get_env(name, "") == "" ->
        ["#{at}: the environment variable #{name} is not set"]

      true ->
        []
    end
  end

  defp need(ok?, why), do: if(ok?, do: [], else: [why])

  defp unknown(map, known, at),
    do: for(key <- Map.keys(map) -- known, do: "#{at}#{key}: there is no such key; there are #{Enum.join(known, ", ")}")

  defp text?(text), do: is_binary(text) and String.trim(text) != ""
  defp texts?(list), do: is_list(list) and Enum.all?(list, &text?/1)
  defp whole?(n), do: is_integer(n) and n > 0
  defp prompt?(text), do: text?(text) and String.valid?(text) and String.length(text) <= @most
  defp address?(url), do: is_binary(url) and url =~ ~r{\Ahttps?://[^\s/]+}
  defp for?(tasks), do: match?([_ | _], tasks) and tasks -- ~w(private open) == []

  defp strangers, do: "true when strangers write some of what comes from it"

  defp for_form,
    do:
      ~s([\"private\"] when it sends nothing outside this machine, [\"open\"] when it returns nothing private, or both)

  ## In use

  @doc "The options of `Cascode.Tier.System2` that a level describes, over those that the program gave under its `\"options\"`."
  def options(l, dir, opts) do
    top =
      for {key, option} <- [
            gateway: :gateway,
            local: :local,
            think_models: :think_models,
            class: :class,
            profile: :profile
          ],
          value = l[to_string(key)],
          do: {option, value}

    keys =
      for {key, option} <- [{"key", :api_key}, {"private_key", :private_key}],
          l[key],
          do: {option, System.fetch_env!(l[key])}

    recipes = if l["recipes"], do: [recipes: l["recipes"]], else: []

    helpers =
      for {name, a} <- l["agents"] || %{}, into: %{} do
        backend = if r = a["remote"], do: [backend: {Remote, socket: r["socket"], cwd: r["cwd"], for: tasks(r["for"])}]
        in_place = if a["in_place"], do: [in_place: true], else: []
        # where the memory is, and as whom, is the agent's
        a = if m = a["memory"], do: %{a | "memory" => helped(l["memory"], m)}, else: a

        {name,
         [description: a["about"]] |> Keyword.merge(own(a, l, dir, opts)) |> Keyword.merge(in_place ++ (backend || []))}
      end

    # told unless the file or the program says otherwise
    said = for {key, option} <- [{"today", :today}, {"guard", :guard}], is_boolean(l[key]), do: {option, l[key]}
    own = [today: true] |> Keyword.merge(own(l, l, dir, opts)) |> Keyword.merge(top ++ keys ++ recipes ++ said)
    # those that the program gave stay
    if helpers == %{}, do: own, else: Keyword.update(own, :delegates, helpers, &Map.merge(&1, helpers))
  end

  defp helped(agents, own),
    do: agents |> Map.take(~w(url key board name boards untrusted)) |> Map.put("remind", 0) |> Map.merge(own)

  defp own(a, l, dir, opts) do
    given = (opts[:models] || %{})[a["options"]] || []
    given = if is_function(given, 0), do: given.(), else: given

    plain =
      for {key, option} <- [{"model", :model}, {"prompt", :prompt}, {"tools", :tools}, {"think_tokens", :think_tokens}],
          v = a[key],
          do: {option, v}

    caps = for {key, option} <- @caps, v = a[key], do: {option, v}
    skills = if a["skills"], do: [skills: Path.expand(a["skills"], dir)], else: []
    context = if a["context_chars"], do: [context: [limit: a["context_chars"]]], else: []
    tools = for name <- a["tools"] || [], t = tool(l, name) || given(opts, name), do: t

    given
    |> Keyword.merge(plain ++ caps ++ skills ++ context ++ of_files(a["files"], dir) ++ of_memory(a["memory"]))
    |> untrusted(a)
    |> then(&if(a["thinking"], do: thinking(&1, a["thinking"]), else: &1))
    |> then(&if(tools == [], do: &1, else: Keyword.update(&1, :catalog, tools, fn more -> tools ++ more end)))
  end

  # added to what the program gave
  defp untrusted(options, a) do
    said = for {key, option} <- [{"files", :workspace}, {"memory", :recall}], a[key]["untrusted"], do: option

    cond do
      a["untrusted"] || options[:untrusted] == true -> Keyword.put(options, :untrusted, true)
      said == [] -> options
      true -> Keyword.update(options, :untrusted, said, &Enum.uniq(&1 ++ said))
    end
  end

  defp thinking(options, effort),
    do: Keyword.put(options, :request, Map.put(options[:request] || %{}, "reasoning_effort", effort))

  defp of_files(nil, _), do: []

  defp of_files(f, dir) do
    find = for k <- ~w(places each)a, n = f[to_string(k)], do: {k, n}

    [workspace: Path.expand(f["path"], dir), denied: Enum.uniq(@denied ++ (f["denied"] || []))] ++
      if(find == [], do: [], else: [find: find]) ++ if(f["open"], do: [open: [:workspace]], else: [])
  end

  defp of_memory(nil), do: []

  defp of_memory(m) do
    graph = graph(m)
    {recall, remind} = {m["recall"] || 10, m["remind"] || 4}

    if(recall > 0, do: [recall: Graphboard.recall([top_k: recall] ++ graph)], else: []) ++
      if(remind > 0, do: [remind: Graphboard.remind([top_k: remind] ++ graph)], else: []) ++
      if(m["note"], do: [note: Graphboard.note(graph)], else: [])
  end

  # the key as a function, so that no report of a crash shows it
  defp graph(m) do
    [url: m["url"], board: m["board"]] ++
      if(m["name"], do: [name: m["name"]], else: []) ++
      if(m["boards"], do: [boards: m["boards"]], else: []) ++
      if(m["key"], do: [key: fn -> System.fetch_env!(m["key"]) end], else: [])
  end

  @doc "The hooks by which the agent's memory keeps what was said, when the description asks for it. They start a process, linked to the caller."
  def hooks(%{"memory" => %{"keep" => keep} = m}) when keep not in [nil, false] do
    own = if is_map(keep), do: keep, else: %{}

    named =
      for {k, option} <- [{"idle_ms", :idle}, {"said_chars", :said_chars}, {"person", :person}],
          v = own[k],
          do: {option, v}

    Graphboard.keep(named ++ graph(m))
  end

  def hooks(_), do: []

  @doc "What the session is told of the agent: the tools whose calls wait for a yes, and how many exchanges go along."
  def session(nil), do: []

  def session(l),
    do: if(l["ask"], do: [ask: l["ask"]], else: []) ++ if(l["exchanges"], do: [exchanges: l["exchanges"]], else: [])

  defp helpers(l), do: if(is_map(l["agents"]), do: l["agents"] |> Map.values() |> Enum.filter(&is_map/1), else: [])

  defp served(l) do
    # a server that is wrong is named in its own place
    for {_, %{"tools" => %{} = tools}} <- if(is_map(l["servers"]), do: l["servers"], else: %{}),
        name <- Map.keys(tools),
        do: name
  end

  # a tool of a server, as an entry of the catalog
  defp tool(l, name) do
    Enum.find_value(l["servers"] || %{}, fn {_, %{"tools" => tools} = s} ->
      if t = tools[name] do
        key = s["key"]
        headers = if key, do: [headers: fn -> [{"authorization", "Bearer " <> System.fetch_env!(key)}] end], else: []
        timeout = if s["timeout_ms"], do: [timeout: s["timeout_ms"]], else: []

        MCP.tool(
          [url: s["url"]] ++ headers ++ timeout,
          [
            name: name,
            description: t["about"],
            parameters: t["input"],
            example: t["example"] || %{},
            for: tasks(t["for"]),
            always: t["always"] || %{}
          ] ++
            if(t["as"], do: [as: t["as"]], else: []) ++
            for(
              {key, option} <- [{"sends", :sends}, {"untrusted", :untrusted}, {"acts", :acts}],
              t[key],
              do: {option, true}
            )
        )
      end
    end)
  end

  defp given(opts, name), do: Enum.find(opts[:tools] || [], &(&1[:name] == name))

  defp tasks(names), do: Enum.map(names, &%{"private" => :private, "open" => :open}[&1])

  ## While it runs

  @doc "Why a change of the setting `\"agent\"` is not right, each place in words."
  def wrong_change(nil, _), do: ["agent: this environment has no model"]

  def wrong_change(level, %{} = set) do
    helpers = level["agents"] || %{}
    agents = Map.get(set, "agents", %{})

    limits =
      for {_, a} <- [{nil, set} | if(is_map(agents), do: Map.to_list(agents), else: [])],
          is_map(a),
          do: a["think_tokens"]

    [
      changes(Map.delete(set, "agents"), @live, "agent."),
      need(
        Enum.all?(limits, &is_nil/1) or level["options"] != nil or level["think_models"] not in [nil, []],
        "agent.think_tokens: the description names no think_models, the models that take such a limit"
      ),
      if is_map(agents) do
        for {name, a} <- agents do
          cond do
            not is_map_key(helpers, name) -> "agent.agents.#{name}: there is no such helper"
            not is_map(a) -> "agent.agents.#{name}: a JSON object"
            helpers[name]["in_place"] && a["thinking"] -> "agent.agents.#{name}.thinking: it thinks as the agent does"
            true -> changes(a, ["on" | @live], "agent.agents.#{name}.")
          end
        end
      else
        "agent.agents: a JSON object, by the helper's name"
      end
    ]
    |> List.flatten()
  end

  def wrong_change(_, _), do: ["agent: a JSON object"]

  defp changes(set, known, at) do
    [
      for(key <- Map.keys(set) -- known, do: "#{at}#{key}: this is changed in the description, not while it runs"),
      need(not is_map_key(set, "on") or is_boolean(set["on"]), at <> "on: true or false"),
      need(
        not is_map_key(set, "prompt") or prompt?(set["prompt"]),
        "#{at}prompt: a text of at most #{@most} characters"
      ),
      need(
        not is_map_key(set, "thinking") or text?(set["thinking"]),
        at <> "thinking: a text, as the model's server takes it"
      ),
      if(is_map_key(set, "think_tokens"), do: limit(set["think_tokens"], at), else: []),
      for(
        k <- ~w(steps tokens time_ms result_chars),
        is_map_key(set, k),
        not whole?(set[k]),
        do: "#{at}#{k}: a whole number above 0"
      )
    ]
  end

  @doc "What was set of the agent, put over what was set before: of each helper, only what is named changes."
  def together(before, set) do
    Map.merge(before, set, fn
      "agents", a, b -> Map.merge(a, b, fn _, a, b -> Map.merge(a, b) end)
      _, _, b -> b
    end)
  end

  @doc "System 2's options, as they were at the start, with what was set since. A recipe in force gives way to it."
  def put(options, set) do
    {helpers, own} = Map.pop(set || %{}, "agents", %{})
    changed = option_names(own)

    options = Map.merge(options, Map.new(changed))
    options = if own["thinking"], do: think(options, own["thinking"]), else: options

    delegates =
      for {name, o} <- options.delegates, get_in(helpers, [name, "on"]) != false, into: %{} do
        set = helpers[name] || %{}
        o = Keyword.merge(o, option_names(set))
        {name, if(set["thinking"], do: thinking(o, set["thinking"]), else: o)}
      end

    %{recipe(options, changed) | delegates: delegates}
  end

  defp option_names(set) do
    for key <- @live -- ["thinking"],
        is_map_key(set, key),
        do: {%{"prompt" => :prompt, "think_tokens" => :think_tokens}[key] || @caps[key], set[key]}
  end

  defp think(%{recipes: recipes, class: class} = options, effort) do
    options = %{options | request: Map.put(options.request, "reasoning_effort", effort)}

    if recipes && is_map(get_in(recipes, ["classes", class, "request"])),
      do: put_in(options.recipes["classes"][class]["request"]["reasoning_effort"], effort),
      else: options
  end

  defp recipe(%{recipes: recipes, class: class} = options, changed) when recipes != nil and class != nil do
    caps = for {k, v} <- changed, k != :prompt, into: %{}, do: {to_string(k), v}
    if recipes["classes"][class], do: update_in(options.recipes["classes"][class], &Map.merge(&1, caps)), else: options
  end

  defp recipe(options, _), do: options
end
