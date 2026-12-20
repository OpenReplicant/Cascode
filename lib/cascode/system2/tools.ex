defmodule Cascode.System2.Tools do
  @moduledoc """
  System 2's tools, served to any backend as one MCP server: a few plain ones, and a search for the rest.

  | Tool | What it does |
  | --- | --- |
  | `read` | a file or folder of the workspace, or the lines that hold a text, read-only; `skills/...` is the skills folder |
  | `recall`, `note` | memory, when the loop is given functions for them (`Cascode.System2.Cognee`) |
  | `delegate` | one sub-agent with a brief, in a run of its own; its report comes back |
  | `ledger` | past decisions, and the full text of any step |
  | `file_gap` | files a missing capability |
  | `find_tools` | searches every other tool by what it does and loads up to three for the next turn |
  | `use_tool` | calls a tool that `find_tools` loaded, or one of a sub-agent's that works in place |
  | one of the catalog | advertised like these when the run's or the recipe's `tools` names it |

  `read`, `recall`, `note`, `delegate`, `find_tools` and `use_tool` are advertised only when there is something behind them.
  A loaded tool is called through `use_tool` and described in the search's result, so loading one changes neither the
  advertised list nor the cached start of the prompt, and works with a backend that reads the list once.

  Every call is a step in the ledger before its result goes back, and the result ends with `[ledger N]`, the entry that
  holds its full text. The `ledger` tool shows outcomes and taught answers only with the option `outcomes: true`: by
  default no label reaches a decision. In a task that is not private, it shows nothing that came from a private one.
  """

  alias Cascode.{Hooks, JSON, Ledger}
  alias Cascode.System2.Recipes

  @shown ~w(decision run step candidate gap)

  @doc "The names among `wanted` that nothing is behind in a run's options."
  def missing(wanted, opts), do: wanted -- names(%{opts | tools: wanted})

  @doc "The names of the advertised tools."
  def names(cfg), do: for({name, _, _, _} <- specs(cfg), do: name)

  @doc "The advertised tools, as MCP lists them."
  def list(cfg) do
    for {name, description, properties, required} <- specs(cfg) do
      schema = %{"type" => "object", "properties" => properties, "required" => required}
      %{"name" => name, "description" => description, "inputSchema" => schema}
    end
  end

  defp specs(cfg) do
    agents = Enum.map_join(cfg.delegates, "; ", fn {name, o} -> "#{name}: #{o[:description]}" end)
    in_place? = Enum.any?(cfg.delegates, fn {_, o} -> o[:in_place] end)

    sees =
      cond do
        not in_place? -> "It sees only the brief."
        Enum.all?(cfg.delegates, fn {_, o} -> o[:in_place] end) -> "It sees this conversation."
        true -> "It sees only the brief, except where it says otherwise."
      end

    [
      (cfg.workspace || cfg.skills) &&
        {"read",
         "Read a file, or list a folder, in the workspace. A long file comes in pages. With find, get only the lines " <>
           "that hold that text, from the file or from every file under the folder, and the files it is in the name of. " <>
           "Read-only.",
         %{
           "path" => string("such as notes/plan.md, or . for the workspace"),
           "start" => integer("first line, from 1"),
           "find" => string("text to look for, such as a name or a number; capitals do not matter")
         }, ["path"]},
      cfg.recall && {"recall", "Search memory for what is known about something.", %{"query" => string()}, ["query"]},
      cfg.note && {"note", "Write one fact to memory.", %{"text" => string()}, ["text"]},
      cfg.delegates != %{} &&
        {"delegate", "Give a sub-agent a task and get its report. #{sees} Agents: #{agents}",
         %{"agent" => %{"type" => "string", "enum" => cfg.delegates |> Map.keys() |> Enum.sort()}, "brief" => string()},
         ["agent", "brief"]},
      {"ledger",
       "Look up past decisions by words#{if cfg.outcomes, do: ", with how they came out"}, or one entry's full text by seq.",
       %{
         "words" => string(),
         "seq" => integer("an entry's number"),
         "from" => integer("character to start at, for a long entry")
       }, []},
      {"file_gap", "File a capability that is missing: what you needed and could not do.", %{"gap" => string()},
       ["gap"]},
      cfg.catalog != [] &&
        {"find_tools", "Search all other tools by what they do. Loads up to three for your next turn only.",
         %{"query" => string("what the tool should do")}, ["query"]},
      cfg.catalog != [] &&
        {"use_tool", "Call a tool that find_tools just loaded.",
         %{"name" => string(), "arguments" => %{"type" => "object"}}, ["name", "arguments"]},
      cfg.catalog == [] && in_place? &&
        {"use_tool", "Only for a sub-agent at work in this conversation: calls a tool that its instructions name.",
         %{"name" => string(), "arguments" => %{"type" => "object"}}, ["name", "arguments"]}
      | for(
          t <- cfg.catalog,
          cfg.tools != nil and t.name in cfg.tools,
          do: {t.name, t.description, t.parameters["properties"] || %{}, t.parameters["required"] || []}
        )
    ]
    |> Enum.filter(
      &(&1 && (cfg.tools == nil or elem(&1, 0) in cfg.tools or with_delegate?(elem(&1, 0), in_place?, cfg)))
    )
  end

  # what works in place calls its own tools through this one, so it is in the list wherever `delegate` is
  defp with_delegate?("use_tool", true, cfg), do: "delegate" in cfg.tools
  defp with_delegate?(_name, _in_place?, _cfg), do: false

  defp string(description \\ nil), do: typed("string", description)
  defp integer(description), do: typed("integer", description)
  defp typed(type, nil), do: %{"type" => type}
  defp typed(type, description), do: %{"type" => type, "description" => description}

  @doc """
  Answers one MCP request (JSON-RPC, as a map), or `nil` for a notification. `ask` reaches the run that owns the
  tools: `{:record, entry}`, `{:load, names}` and `{:loaded?, name}`.
  """
  def mcp(%{"id" => id, "method" => method} = request, cfg, ask) do
    case method do
      "initialize" ->
        version = get_in(request, ["params", "protocolVersion"]) || "2025-06-18"
        info = %{"name" => "cascode", "version" => "0.1.0"}
        ok(id, %{"protocolVersion" => version, "capabilities" => %{"tools" => %{}}, "serverInfo" => info})

      "ping" ->
        ok(id, %{})

      "tools/list" ->
        ok(id, %{"tools" => list(cfg)})

      "tools/call" ->
        {ok?, text} = call(request["params"]["name"], request["params"]["arguments"] || %{}, cfg, ask)
        ok(id, %{"content" => [%{"type" => "text", "text" => text}], "isError" => not ok?})

      _ ->
        error = %{"code" => -32_601, "message" => "no method #{method}"}
        %{"jsonrpc" => "2.0", "id" => id, "error" => error}
    end
  end

  def mcp(_notification, _cfg, _ask), do: nil

  defp ok(id, result), do: %{"jsonrpc" => "2.0", "id" => id, "result" => result}

  @doc """
  Runs one call, records it as a step and returns `{ok?, text}` as the model sees it. `as` is what the step and the hooks
  after it call it, when that is not the tool's name.
  """
  def call(name, args, cfg, ask, as \\ nil) do
    {status, text} =
      try do
        if Enum.any?(specs(cfg), &(elem(&1, 0) == name)),
          do: allowed(name, args, cfg, ask, as || name),
          else: {:error, guard(name, cfg)}
      rescue
        e -> {:error, "#{name} failed: #{Exception.message(e)}"}
      end

    text = scrub(text)
    ok? = status == :ok

    {:ok, seq} =
      ask.({:record, %{"step" => "tool", "tool" => as || name, "arguments" => args, "ok" => ok?, "result" => text}})

    about = %{"run" => cfg.run, "tool" => as || name, "arguments" => args, "result" => text, "ledger" => seq}
    Hooks.tell(cfg.hooks, if(ok?, do: "PostToolUse", else: "PostToolUseFailure"), about)
    {ok?, cut(text, 0, cfg.result_chars) <> "\n[ledger #{seq}]"}
  end

  defp allowed(name, args, cfg, ask, as) do
    case Hooks.guard(cfg.hooks, "PreToolUse", %{"run" => cfg.run, "tool" => as, "arguments" => args}) do
      :ok ->
        run(name, args, cfg, ask)

      {:block, reason} ->
        ask.({:record, Map.put(Hooks.blocked("PreToolUse", reason), "tool", as)})
        {:error, "#{as} was refused: #{reason}"}
    end
  end

  defp run("read", %{"path" => path} = args, cfg, _ask) when is_binary(path) do
    with {:ok, file} <- locate(path, cfg) do
      case args["find"] do
        text when text in [nil, ""] -> read(file, path, max(args["start"] || 1, 1), cfg.result_chars)
        text when is_binary(text) -> find(file, path, text, cfg)
      end
    end
  end

  defp run("recall", %{"query" => q}, %{recall: f}, _ask) when is_function(f) and is_binary(q), do: f.(q)
  defp run("note", %{"text" => t}, %{note: f}, _ask) when is_function(f) and is_binary(t), do: f.(t)

  defp run("delegate", %{"agent" => agent, "brief" => brief}, cfg, ask) when is_binary(brief) do
    case cfg.delegates do
      %{^agent => opts} -> cfg.start_delegate.(agent, opts, brief, ask)
      _ -> {:error, "No agent named #{inspect(agent)}. Agents: #{cfg.delegates |> Map.keys() |> Enum.join(", ")}"}
    end
  end

  defp run("ledger", %{"seq" => seq} = args, cfg, _ask) when is_integer(seq) do
    case Enum.find(visible(cfg), &(&1["seq"] == seq)) do
      nil -> {:error, "No entry #{seq} to show."}
      %{"entry" => %{"result" => text}} -> {:ok, cut(text, max(args["from"] || 0, 0), cfg.result_chars)}
      %{"entry" => entry} -> {:ok, cut(JSON.encode!(entry), max(args["from"] || 0, 0), cfg.result_chars)}
    end
  end

  defp run("ledger", args, cfg, _ask) do
    words = words(args["words"] || "")
    entries = visible(cfg)
    outcomes = for %{"entry" => %{"kind" => "outcome"} = e} <- entries, into: %{}, do: {e["decision"], e["outcome"]}

    lines =
      for %{"seq" => seq, "at" => at, "entry" => %{"kind" => kind} = e} <- entries,
          kind in ["decision", "taught"],
          text = JSON.encode!(e),
          words == [] or Enum.any?(words, &String.contains?(String.downcase(text), &1)) do
        came = if outcomes[seq], do: " outcome: #{outcomes[seq] |> JSON.encode!() |> String.slice(0, 200)}", else: ""
        "#{seq} #{at} #{String.slice(text, 0, 300)}#{came}"
      end

    {:ok, if(lines == [], do: "No decision matches.", else: lines |> Enum.take(-10) |> Enum.join("\n"))}
  end

  defp run("file_gap", %{"gap" => gap}, _cfg, ask) when is_binary(gap) do
    {:ok, seq} = ask.({:record, %{"kind" => "gap", "gap" => gap}})
    {:ok, "Filed as ledger entry #{seq}."}
  end

  defp run("find_tools", %{"query" => query}, cfg, ask) when is_binary(query) and cfg.catalog != [] do
    case search(query, cfg.catalog) do
      [] ->
        {:ok, "No tool matches. Try other words for what it should do, or call file_gap with what is missing."}

      found ->
        ask.({:load, Enum.map(found, & &1.name)})

        {:ok,
         Enum.map_join(found, "\n\n", fn t ->
           example = JSON.encode!(%{"name" => t.name, "arguments" => t.example})
           "#{t.name}: #{t.description}\nParameters: #{JSON.encode!(t.parameters)}\nExample: use_tool #{example}"
         end) <> "\n\nLoaded for your next turn only."}
    end
  end

  defp run("use_tool", %{"name" => name} = args, cfg, ask) when is_binary(name) and cfg.catalog != [] do
    tool = Enum.find(cfg.catalog, &(&1.name == name))

    if tool && ask.({:loaded?, name}) == {:ok, true},
      do: tool.run.(args["arguments"] || %{}),
      else: {:error, guard(name, cfg)}
  end

  defp run("use_tool", _args, _cfg, _ask),
    do:
      {:error, "No sub-agent is at work, so there is nothing for use_tool to call. Give the work to one with delegate."}

  defp run(name, args, cfg, _ask) do
    case Enum.find(cfg.catalog, &(&1.name == name)) || Enum.find(list(cfg), &(&1["name"] == name)) do
      nil ->
        {:error, guard(name, cfg)}

      %{run: run} ->
        run.(args)

      tool ->
        {:error, "#{name} cannot take #{JSON.encode!(args)}. Parameters: #{JSON.encode!(tool["inputSchema"])}"}
    end
  end

  @doc "What a call to a tool that is not loaded gets: the step that would load it."
  def guard(name, %{in_place: true} = cfg) do
    names = Enum.map_join(list(cfg), ", ", & &1["name"])

    ~s(You are the sub-agent now, and #{name} is not yours. Call use_tool with "name" one of #{names}, or end with your report.)
  end

  def guard(name, %{catalog: []} = cfg) do
    "#{name} is not a tool here. Tools: #{Enum.map_join(list(cfg), ", ", & &1["name"])}."
  end

  def guard(name, _cfg) do
    query = name |> String.replace(~r/[^a-zA-Z0-9]+/, " ") |> String.trim()

    ~s|#{name} is not loaded. Call find_tools with {"query": "#{query}"} first, then call what it returns with use_tool.|
  end

  defp search(query, catalog) do
    asked = words(query)

    catalog
    |> Enum.map(fn t ->
      {name, description} = {words(t.name), words(t.description)}
      {Enum.sum(for w <- asked, do: count(w in name) * 2 + count(w in description)), t}
    end)
    |> Enum.filter(fn {score, _} -> score > 0 end)
    |> Enum.sort_by(fn {score, t} -> {-score, t.name} end)
    |> Enum.take(3)
    |> Enum.map(&elem(&1, 1))
  end

  defp count(true), do: 1
  defp count(false), do: 0

  @filler ~w(a an and the to of for in on with from by or is it tool)
  defp words(text) do
    text
    |> String.downcase()
    |> String.split(~r/[^\p{L}\p{N}]+/u, trim: true)
    |> Enum.reject(&(&1 in @filler))
    |> Enum.map(&if(String.length(&1) > 3, do: String.trim_trailing(&1, "s"), else: &1))
    |> Enum.uniq()
  end

  defp visible(cfg) do
    shown = if cfg.outcomes, do: ["outcome", "taught" | @shown], else: @shown
    lines = Ledger.read(cfg.ledger_path)
    lines = if cfg.private, do: lines, else: open(lines, cfg.unmarked)
    Enum.filter(lines, &(&1["entry"]["kind"] in shown))
  end

  # the entries of open runs, and the decisions and what was taught on open inputs
  defp open(lines, unmarked) do
    lines
    |> Enum.reduce({[], MapSet.new()}, fn %{"seq" => seq, "entry" => e} = line, {kept, seqs} ->
      from = e["run"] || e["decision"] || (is_map(e["by"]) && e["by"]["run"])

      open? =
        cond do
          e["kind"] == "run" -> e["private"] == false
          from -> from in seqs
          is_map(e["input"]) -> not Recipes.private?(e["input"], unmarked)
          true -> false
        end

      if open?, do: {[line | kept], MapSet.put(seqs, seq)}, else: {kept, seqs}
    end)
    |> elem(0)
    |> Enum.reverse()
  end

  # A path stays inside its folder: no "..", no absolute path, no symlink on the way, and no denied name.
  defp locate(path, cfg) do
    {root, parts} =
      case Path.split(path) do
        ["skills" | rest] when cfg.skills != nil -> {cfg.skills, rest}
        parts -> {cfg.workspace, Enum.reject(parts, &(&1 == "."))}
      end

    denied = Enum.find(parts, fn p -> Enum.any?(cfg.denied, &String.starts_with?(p, &1)) end)

    cond do
      root == nil -> {:error, "There is no workspace in this run."}
      Path.type(path) != :relative or ".." in parts -> {:error, "#{path} is outside the workspace."}
      denied -> {:error, "#{denied} may not be read."}
      symlink?(root, parts) -> {:error, "#{path} goes through a link, which may lead outside the workspace."}
      true -> {:ok, Path.join([root | parts])}
    end
  end

  defp symlink?(root, parts) do
    parts |> Enum.scan(root, &Path.join(&2, &1)) |> Enum.any?(&match?({:ok, %{type: :symlink}}, File.lstat(&1)))
  end

  defp read(file, path, start, max) do
    case File.stat(file) do
      {:ok, %{type: :directory}} ->
        names = for n <- file |> File.ls!() |> Enum.sort(), do: if(File.dir?(Path.join(file, n)), do: n <> "/", else: n)
        {:ok, if(names == [], do: "(an empty folder)", else: Enum.join(names, "\n"))}

      {:ok, %{type: :regular, size: size}} when size <= 5_000_000 ->
        lines = file |> File.read!() |> String.split("\n")
        {:ok, page(Enum.drop(lines, start - 1), start, length(lines), max)}

      {:ok, %{type: :regular, size: size}} ->
        {:error, "#{path} is too large to read (#{size} bytes)."}

      _ ->
        {:error, "There is no file #{path}."}
    end
  end

  # whole lines, as many as fit; at least one, which is cut like any long result. What is left out is said first
  defp page(lines, start, total, max) do
    fit =
      lines
      |> Enum.scan(0, &(String.length(&1) + 1 + &2))
      |> Enum.take_while(&(&1 <= max - 100))
      |> length()
      |> max(1)

    text = lines |> Enum.take(fit) |> Enum.join("\n")
    stop = start + fit - 1

    cond do
      start > total -> "(the file has only #{total} lines)"
      start == 1 and stop >= total -> text
      stop >= total -> "(lines #{start} to #{total}, the last)\n" <> text
      true -> "(lines #{start} to #{stop} of #{total}; for more, start at #{stop + 1})\n" <> text
    end
  end

  @named 20
  @found 40
  @line 1000
  defp find(file, path, text, cfg) do
    with {:ok, _} <- File.stat(file) do
      # over a whole file first, so that only the few that hold it are taken line by line
      like = Regex.compile!(Regex.escape(text), "iu")
      text = String.downcase(text)
      files = file |> under(path, cfg) |> Enum.to_list()
      named = for {_, p} <- files, p != path, String.contains?(String.downcase(Path.basename(p)), text), do: p
      found = files |> Stream.flat_map(&matches(&1, text, like)) |> Enum.take(@found + 1)
      more = if length(found) > @found, do: ["[more lines hold it; look for something rarer]"], else: []
      all = Enum.take(named, @named) ++ Enum.take(found, @found) ++ more
      {:ok, if(all == [], do: "Nothing in #{path} holds it.", else: Enum.join(all, "\n"))}
    else
      _ -> {:error, "There is no file #{path}."}
    end
  end

  # the files at or under a path that `read` would read, each with the path to ask for it by
  defp under(file, path, cfg) do
    case File.lstat(file) do
      {:ok, %{type: :directory}} ->
        file
        |> File.ls!()
        |> Enum.sort()
        |> Enum.reject(fn n -> Enum.any?(cfg.denied, &String.starts_with?(n, &1)) end)
        |> Stream.flat_map(&under(Path.join(file, &1), if(path == ".", do: &1, else: Path.join(path, &1)), cfg))

      {:ok, %{type: :regular, size: size}} when size <= 5_000_000 ->
        [{file, path}]

      _ ->
        []
    end
  end

  defp matches({file, path}, text, like) do
    with {:ok, all} <- File.read(file), true <- String.valid?(all), true <- Regex.match?(like, all) do
      for {line, n} <- all |> String.split("\n") |> Enum.with_index(1), String.contains?(String.downcase(line), text) do
        line = if String.length(line) > @line, do: String.slice(line, 0, @line) <> " [cut]", else: line
        "#{path}:#{n}: #{line}"
      end
    else
      _ -> []
    end
  end

  defp cut(text, from, max) do
    total = String.length(text)
    part = String.slice(text, from, max)
    stop = from + String.length(part)
    if stop < total, do: part <> "\n[characters #{from} to #{stop} of #{total}]", else: part
  end

  # bytes that are not UTF-8 cannot go into the ledger or a JSON reply
  defp scrub(text) do
    if String.valid?(text),
      do: text,
      else: text |> String.chunk(:valid) |> Enum.map_join(&if(String.valid?(&1), do: &1, else: "\uFFFD"))
  end
end
