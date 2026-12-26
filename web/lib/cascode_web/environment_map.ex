defmodule CascodeWeb.EnvironmentMap do
  @moduledoc "An environment as a map (`CascodeWeb.Map`): what it senses, the levels that are asked, what the agent has, what is done."
  alias Cascode.Environment
  import CascodeWeb.Components, only: [level: 1]

  @own ~w(read recall note delegate ledger file_gap find_tools use_tool)

  @doc "The map. `settings` and `stats` are those of the session, for what is off and how much each level answered."
  def of(env, settings, stats) do
    agent = Environment.level(env, "model")
    counts = for {tier, n} <- stats.levels, into: %{}, do: {level(tier), n}

    senses =
      for {name, s} <- Enum.sort(env.senses) do
        off = settings["senses"][name]["on"] == false
        %{id: "sense:" <> name, group: "senses", title: name, about: source(s), off: off}
      end

    levels =
      for %{"level" => name} = l <- env.levels do
        about = if name == "model", do: settings_model(l), else: about(l)

        %{
          id: "level:" <> name,
          group: "levels",
          title: name,
          about: about,
          count: counts[name],
          strong: name == "model"
        }
      end

    has = if agent, do: has(agent, settings["agent"] || %{}), else: []

    actions =
      for {name, a} <- Enum.sort(env.actions) do
        yes = if a["ask"], do: "after your yes: "
        %{id: "action:" <> name, group: "actions", title: name, about: "#{yes}#{does(a)}", strong: a["ask"] == true}
      end

    groups = [
      %{id: "senses", title: "What it senses", column: 0},
      %{id: "levels", title: "Who decides, in order", column: 1},
      %{id: "actions", title: "What it does", column: 2}
    ]

    %{
      groups: groups ++ if(has == [], do: [], else: [%{id: "has", title: "What the model has", column: 2}]),
      parts: senses ++ levels ++ actions ++ has,
      links: links(env, has != [])
    }
  end

  defp links(env, has?) do
    ids = for l <- env.levels, do: "level:" <> l["level"]
    first = if ids == [], do: [], else: [%{from: "senses", to: hd(ids)}]
    next = for [a, b] <- Enum.chunk_every(ids, 2, 1, :discard), do: %{from: a, to: b, loose: true}

    first ++
      next ++
      Enum.flat_map(env.levels, fn
        %{"level" => "rules", "rules" => rules} ->
          rules |> Enum.map(&action(env, &1["action"])) |> Enum.uniq() |> to("level:rules")

        %{"level" => level} ->
          [%{from: "level:" <> level, to: "actions"}]
      end) ++ if(has?, do: [%{from: "level:model", to: "has"}], else: [])
  end

  defp to(actions, from), do: for(a <- actions, a, do: %{from: from, to: "action:" <> a})

  # where there is a reply, what is not an action's name is its words
  defp action(env, name) do
    if is_map_key(env.actions, name),
      do: name,
      else: Enum.find_value(env.actions, fn {n, a} -> a["do"] == "reply" && n end)
  end

  defp has(l, set) do
    given = (l["tools"] || []) -- (@own ++ Enum.flat_map(l["servers"] || %{}, fn {_, s} -> Map.keys(s["tools"]) end))
    row = fn id, title, about -> %{id: id, group: "has", title: title, about: about} end

    if(m = l["memory"], do: [row.("memory", "Memory", "board #{m["board"]}")], else: []) ++
      if(f = l["files"], do: [row.("files", "Files", Path.basename(f["path"]))], else: []) ++
      if(given == [], do: [], else: [row.("tools", "Tools", Enum.join(given, ", "))]) ++
      for(
        {name, s} <- Enum.sort(l["servers"] || %{}),
        do: row.("server:" <> name, name, s["tools"] |> Map.keys() |> Enum.join(", "))
      ) ++
      for {name, a} <- Enum.sort(l["agents"] || %{}) do
        "agent:#{name}"
        |> row.(name, a["about"])
        |> Map.merge(%{off: get_in(set, ["agents", name, "on"]) == false, strong: true})
      end
  end

  @doc "The parts that a turn went through so far."
  def at_work(env, turn) do
    agent = Environment.level(env, "model")
    tried = for l <- turn.tried, do: "level:" <> level(l["tier"])
    model = if turn.run, do: ["level:model"], else: []
    steps = if agent, do: Enum.flat_map(turn.steps, &part(&1, agent)), else: []
    done = if turn.state == :answered, do: ["action:#{action(env, turn.action)}"], else: []
    Enum.uniq(["sense:#{turn.source}" | tried ++ model ++ steps ++ done])
  end

  defp part(%{kind: :agent, name: name}, _), do: ["agent:#{name}"]
  defp part(%{kind: :tool, name: "read"}, _), do: ["files"]
  defp part(%{kind: :tool, name: name}, _) when name in ~w(recall note), do: ["memory"]

  defp part(%{kind: :tool, name: name}, l),
    do: [
      Enum.find_value(l["servers"] || %{}, "tools", fn {s, %{"tools" => t}} -> is_map_key(t, name) && "server:" <> s end)
    ]

  defp part(_, _), do: []

  ## In a few words

  defp settings_model(l), do: l["model"] || l["class"] || "asked what no other knows"

  defp source(%{"from" => "person"}), do: "a person's messages"
  defp source(%{"from" => "post"}), do: "sent by a program"
  defp source(%{"from" => "actions"}), do: "what it did itself"
  defp source(%{"from" => "timer", "at" => at}), do: "at #{at}"
  defp source(%{"from" => "timer"} = s), do: "every #{s["every_ms"] / 1000} s" |> String.replace(".0 ", " ")
  defp source(%{"from" => "file"} = s), do: Path.basename(s["path"])
  defp source(s), do: String.replace(s["url"], ~r{\Ahttps?://}, "")

  defp about(%{"level" => "rules", "rules" => rules}),
    do: "#{length(rules)} #{if length(rules) == 1, do: "rule", else: "rules"}"

  defp about(%{"level" => "cache"}), do: "the very same event"
  defp about(%{"level" => "nearest"}), do: "the most alike cases"
  defp about(%{"level" => "decider", "decider" => name}), do: name
  defp about(%{"level" => "skills"} = l), do: Enum.map_join(l["dirs"], ", ", &Path.basename/1)

  defp does(%{"do" => "http"} = a), do: String.replace(a["url"], ~r{\Ahttps?://}, "")
  defp does(%{"do" => "tool"} = a), do: "tool #{a["tool"]}"
  defp does(%{"do" => "reply"}), do: "the answer goes back"
  defp does(%{"do" => "nothing"}), do: "nothing is done"
end
