defmodule CascodeWeb.EnvironmentLive do
  @moduledoc """
  One environment: how it is doing, a map of its parts (`CascodeWeb.EnvironmentMap`) that light up as events go through, its events
  with what was decided and by which level, and a form to try one. A part that is picked says what it is beside the map, with the
  settings that may change while it runs. What it may do and reach, what is written down and what waits for a yes are shown and not
  changed here: those are changed in the description.
  """
  use Phoenix.LiveView
  import CascodeWeb.Components
  alias Cascode.Session
  alias CascodeWeb.{EnvironmentMap, Feed, Fields}
  alias Phoenix.LiveView.JS

  @every 2_000
  # how many events are shown; the page of decisions has the rest
  @shown 25

  @impl true
  def mount(params, session, socket) do
    case Feed.join(socket, params, session) do
      {:none, path} ->
        {:ok, redirect(socket, to: path)}

      socket ->
        if connected?(socket), do: Process.send_after(self(), :look, @every)

        first = %{
          facts: %{},
          stats: nil,
          settings: nil,
          chosen: %{},
          wrong: nil,
          saved: nil,
          pick: nil,
          filled: %{},
          tried: nil,
          map: nil,
          part: nil
        }

        {:ok, socket |> assign(first) |> assign(page_title: socket.assigns.title) |> look() |> facts()}
    end
  end

  defp look(socket) do
    s = socket.assigns.session
    env = socket.assigns.env || Feed.known(s)
    pick = socket.assigns.pick || (env && env |> kinds() |> List.first() |> then(&(&1 && elem(&1, 0))))

    {stats, settings} = {Session.stats(s), Session.settings(s)}
    map = env && EnvironmentMap.of(env, settings, stats)
    assign(socket, env: env, pick: pick, stats: stats, settings: settings, chosen: Session.chosen(s), map: map)
  catch
    :exit, _ -> socket
  end

  # what the events that are shown said, from the ledger; a turn has only their names
  defp facts(socket) do
    known = socket.assigns.facts

    facts =
      for t <- shown(socket.assigns.turns), t.event, into: %{} do
        {t.event, known[t.event] || words_of(Session.entry(socket.assigns.session, t.event))}
      end

    assign(socket, facts: facts)
  catch
    :exit, _ -> socket
  end

  defp shown(turns), do: turns |> Enum.reverse() |> Enum.take(@shown)

  defp words_of(%{"event" => %{"data" => %{} = data}}) do
    data
    |> Enum.sort()
    |> Enum.map_join(" · ", fn {k, v} -> "#{k} #{if is_binary(v), do: v, else: JSON.encode!(v)}" end)
    |> cut(200)
  end

  defp words_of(_), do: ""

  @impl true
  def handle_info(:look, socket) do
    Process.send_after(self(), :look, @every)
    {:noreply, look(socket)}
  end

  def handle_info(msg, socket) do
    {:noreply, socket} = Feed.info(msg, socket)
    {:noreply, socket |> facts() |> lit(msg)}
  end

  defp lit(%{assigns: %{env: env, session: _}} = socket, {Session, _, {:turn, turn}}) when env != nil,
    do: CascodeWeb.Map.live(socket, "map", EnvironmentMap.at_work(env, turn))

  defp lit(socket, _), do: socket

  @impl true
  def handle_event("answer", %{"asked" => id, "yes" => yes}, socket) do
    case Integer.parse(id) do
      {id, ""} -> Feed.call(socket, &Session.answer(&1, id, yes == "true"))
      _ -> {:noreply, socket}
    end
  end

  def handle_event("part", params, socket) do
    part = Enum.find(socket.assigns.map.parts, &(&1.id == params["part"]))
    {:noreply, assign(socket, part: part && part.id, wrong: nil, saved: nil)}
  end

  # another type has other fields
  def handle_event("fill", %{"pick" => pick} = params, socket) do
    filled = if pick == socket.assigns.pick, do: params["field"] || %{}, else: %{}
    {:noreply, assign(socket, pick: pick, filled: filled, tried: nil)}
  end

  def handle_event("try", %{"pick" => pick, "how" => how} = params, socket) do
    filled = params["field"] || %{}
    socket = assign(socket, pick: pick, filled: filled)
    server = socket.assigns.session

    case event(socket.assigns.env, pick, filled) do
      nil ->
        {:noreply, socket}

      event when how == "send" ->
        {:noreply, socket |> assign(tried: send_it(server, event)) |> look()}

      event ->
        # an operator or an embedder may take its time
        {:noreply, socket |> assign(tried: :asking) |> start_async(:preview, fn -> Session.preview(server, event) end)}
    end
  end

  def handle_event("sense", %{"source" => source} = p, socket) do
    with {:ok, count} <- whole(p["count"]),
         {:ok, ms} <- ms(p["seconds"]),
         {:ok, age} <- if(p["age"] in [nil, ""], do: {:ok, nil}, else: ms(p["age"])) do
      set = %{"on" => p["on"] == "true", "age_ms" => age, "limit" => %{"count" => count, "ms" => ms}}
      configure(socket, source, %{"senses" => %{source => set}})
    else
      :error -> {:noreply, assign(socket, wrong: {source, "a limit and an age are numbers"}, saved: nil)}
    end
  end

  # only what was changed is set, so that the rest goes on following the description
  def handle_event("agent", params, socket) do
    name = params["name"]
    now = socket.assigns.settings["agent"]
    now = if name, do: now["agents"][name], else: now
    at = if name, do: "agent:" <> name, else: "agent"

    case agent(params, now || %{}) do
      {:ok, set} when set == %{} -> {:noreply, assign(socket, wrong: nil, saved: at)}
      {:ok, set} -> configure(socket, at, %{"agent" => if(name, do: %{"agents" => %{name => set}}, else: set)})
      :error -> {:noreply, assign(socket, wrong: {at, "the limits are numbers"}, saved: nil)}
    end
  end

  def handle_event("json", %{"name" => name, "value" => text} = p, socket) when name in ~w(rules interrupt) do
    more = if name == "interrupt", do: %{"messages" => p["messages"]}, else: %{}

    case JSON.decode(text) do
      {:ok, value} -> configure(socket, name, Map.put(more, name, value))
      _ -> {:noreply, assign(socket, wrong: {name, "this is not JSON"}, saved: nil)}
    end
  end

  def handle_event("reset", params, socket) do
    names = params["name"] && [params["name"]]
    {:noreply, socket} = Feed.call(socket, &Session.reset(&1, names))
    {:noreply, socket |> assign(wrong: nil, saved: nil) |> look()}
  end

  def handle_event(_, _, socket), do: {:noreply, socket}

  @impl true
  def handle_async(:preview, {:ok, result}, socket), do: {:noreply, assign(socket, tried: result)}

  def handle_async(:preview, {:exit, _}, socket),
    do: {:noreply, assign(socket, tried: {:error, "a level failed as it was asked"})}

  defp configure(socket, at, set) do
    case Session.configure(socket.assigns.session, set) do
      {:ok, _} -> {:noreply, socket |> assign(wrong: nil, saved: at) |> look()}
      {:error, why} -> {:noreply, assign(socket, wrong: {at, why}, saved: nil)}
    end
  catch
    :exit, _ -> {:noreply, assign(socket, wrong: {at, "it is not answering"}, saved: nil)}
  end

  defp agent(params, now) do
    # a browser sends a line's end as two characters
    text = fn key -> params[key] |> to_string() |> String.replace("\r\n", "\n") |> String.trim() end

    read = fn key ->
      case {key, text.(key)} do
        {_, ""} -> {:ok, now[key]}
        {key, said} when key in ~w(prompt thinking) -> {:ok, said}
        {"time_ms", said} -> ms(said)
        {_, said} -> whole(said)
      end
    end

    all = for key <- Cascode.Environment.Agent.live(), do: {key, read.(key)}
    on = if is_map_key(now, "on"), do: [{"on", {:ok, params["on"] == "true"}}], else: []

    if Enum.any?(all, &(elem(&1, 1) == :error)),
      do: :error,
      else: {:ok, for({key, {:ok, value}} <- all ++ on, value != now[key], into: %{}, do: {key, value})}
  end

  defp whole(text), do: with({n, ""} <- Integer.parse(text || ""), do: {:ok, n}, else: (_ -> :error))
  defp ms(text), do: with({n, ""} <- Float.parse(text || ""), do: {:ok, round(n * 1000)}, else: (_ -> :error))

  # each type of each source, by its place in the list; what other programs send first
  defp kinds(env) do
    all =
      for {source, s} <- Enum.sort_by(env.senses, fn {name, s} -> {s["from"] != "post", name} end),
          {type, t} <- Enum.sort(s["types"]),
          do: {source, type, t}

    for {{source, type, t}, i} <- Enum.with_index(all), do: {to_string(i), source, type, t}
  end

  defp event(env, pick, filled) do
    with {_, source, type, t} <- env && List.keyfind(kinds(env), pick, 0) do
      event = %{"type" => type, "source" => source, "data" => Fields.data(t["data"], filled)}
      if filled["subject"] in [nil, ""], do: event, else: Map.put(event, "subject", filled["subject"])
    end
  end

  defp send_it(server, %{"source" => "person"} = event), do: sent(Session.say(server, event["data"]["text"] || ""))
  defp send_it(server, event), do: sent(Session.event(server, event))

  defp sent({:ok, _}), do: :sent
  defp sent({:error, {_, why}}), do: {:error, why}
  defp sent({:error, why}), do: {:error, why}

  @impl true
  def render(assigns) do
    ~H"""
    <div class="cascode">
      <.header
        base={@base}
        chat={@chat}
        environment={@environment}
        environments={@environments}
        current={:environment}
        up={@up}
        title={@title}
      />
      <div :if={is_nil(@env) or is_nil(@stats)} class="page">
        <p class="hint">It is not answering. It is looked for again every 2 s.</p>
      </div>
      <div :if={@env && @stats} class="page wide">
        <p class="start">{@env.about}</p>
        <.numbers stats={@stats} asking={length(@asking)} />

        <section :for={a <- @asking} class="asking" role="alertdialog" aria-label="It asks">
          <CascodeWeb.ChatLive.asking call={a} />
        </section>

        <section class="card" id="parts">
          <p :if={@chosen != %{}} id="changed">
            Changed since the start:
            <span :for={{name, _} <- @chosen}>
              {name} <button type="button" phx-click="reset" phx-value-name={name}>Back to the description</button>
            </span>
          </p>
          <div class="mapped">
            <CascodeWeb.Map.map
              id="map"
              data={@map}
              selected={@part}
              pick="part"
              assets={@environments <> "/assets"}
              label="What it senses, who decides, what the model has and what it does. The same parts are buttons beside it."
            />
            <div id="part">
              <button :if={@part} type="button" class="back" phx-click="part">All parts</button>
              <.part
                id={@part}
                env={@env}
                map={@map}
                settings={@settings}
                stats={@stats}
                wrong={@wrong}
                saved={@saved}
              />
            </div>
          </div>
        </section>

        <div class="columns">
          <div>
            <.events turns={shown(@turns)} facts={@facts} base={@base} asking={Enum.map(@asking, & &1[:decision])} />
            <.refused :if={@stats.refused.last != []} last={@stats.refused.last} />
          </div>
          <.try_one env={@env} pick={@pick} filled={@filled} tried={@tried} />
        </div>
      </div>
    </div>
    """
  end

  attr :id, :string, required: true
  attr :env, :any, required: true
  attr :map, :map, required: true
  attr :settings, :map, required: true
  attr :stats, :map, required: true
  attr :wrong, :any, required: true
  attr :saved, :any, required: true

  # what was picked on the map, with what may be set of it
  defp part(%{id: nil} = assigns) do
    ~H"""
    <h2>Its parts</h2>
    <p class="note">Pick one to see what it is and to set it.</p>
    <CascodeWeb.Map.parts data={@map} pick="part" />
    <.shares stats={@stats} levels={Enum.map(@env.levels, & &1["level"])} />
    """
  end

  defp part(%{id: "sense:" <> name} = assigns) do
    assigns = assign(assigns, name: name, s: assigns.env.senses[name], set: assigns.settings["senses"][name])

    ~H"""
    <h2>{@name} <small>{from(@s)}</small></h2>
    <p :if={@s["about"]}>{@s["about"]}</p>
    <ul>
      <li :for={{type, t} <- Enum.sort(@s["types"])}>
        <code>{type}</code> {t["about"]}
        <span class="note">{fields(t["data"])}</span>
      </li>
    </ul>
    <p :if={@s["forget"] != []}>Never written down: <code :for={f <- @s["forget"]}>{f}</code></p>
    <p :if={@s["digest"] != []}>Written down as a digest: <code :for={f <- @s["digest"]}>{f}</code></p>
    <form :if={@set} id={"sense-#{@name}"} class="set" phx-submit="sense">
      <input type="hidden" name="source" value={@name} />
      <label class="tick"><input type="checkbox" name="on" value="true" checked={@set["on"]} /> On</label>
      <label>At most, events <input type="number" name="count" min="1" value={@set["limit"]["count"]} /></label>
      <label>in so many seconds
      <input type="number" name="seconds" min="0.001" step="any" value={sec(@set["limit"]["ms"])} /></label>
      <label>Too old after, seconds
      <input type="number" name="age" min="0.001" step="any" value={sec(@set["age_ms"])} placeholder="never" /></label>
      <button type="submit">Save</button>
      <.word at={@name} wrong={@wrong} saved={@saved} />
    </form>
    """
  end

  defp part(%{id: "level:rules"} = assigns) do
    ~H"""
    <h2>rules</h2>
    <p>The first that holds says what to do.</p>
    <ul>
      <li :for={r <- @settings["rules"]}>{words(r["when"])} → <strong>{r["action"]}</strong></li>
    </ul>
    <details id="rules" phx-mounted={JS.ignore_attributes(["open"])}>
      <summary>Change them</summary>
      <form phx-submit="json">
        <input type="hidden" name="name" value="rules" />
        <textarea name="value" rows="14" aria-label="The rules, as JSON" spellcheck="false" phx-debounce="blur">{pretty(@settings["rules"])}</textarea>
        <button type="submit">Save the rules</button>
        <.word at="rules" wrong={@wrong} saved={@saved} />
      </form>
    </details>
    """
  end

  defp part(%{id: "level:model"} = assigns) do
    assigns = assign(assigns, l: Cascode.Environment.level(assigns.env, "model"))

    ~H"""
    <h2>model <small>{@l["model"] || @l["class"]}</small></h2>
    <p>It is asked what no quicker level knows.</p>
    <.agent name={nil} set={@settings["agent"]} l={@l} wrong={@wrong} saved={@saved} />
    <dl class="facts">
      <.fact :if={@l["gateway"]} name="Model server">{@l["gateway"]}</.fact>
      <.fact :if={@l["options"]} name="Also">what the program gave as {@l["options"]}</.fact>
      <.fact name="Its tools">{tools(@l)}</.fact>
      <.fact :if={@l["ask"] not in [nil, []]} name="Waits for your yes">{Enum.join(@l["ask"], ", ")}</.fact>
      <.fact name="A task is">{if @l["private"] == false, do: "not private", else: "private: only local models"}</.fact>
    </dl>
    <details id="cutting" phx-mounted={JS.ignore_attributes(["open"])}>
      <summary>What cuts in on it</summary>
      <form phx-submit="json">
        <input type="hidden" name="name" value="interrupt" />
        <label>
          Messages that waited
          <select name="messages">
            <option value="last" selected={@settings["messages"] == "last"}>only the last is answered</option>
            <option value="each" selected={@settings["messages"] == "each"}>each is answered</option>
          </select>
        </label>
        <textarea name="value" rows="10" aria-label="What cuts in, as JSON" spellcheck="false">{pretty(@settings["interrupt"])}</textarea>
        <button type="submit">Save</button>
        <.word at="interrupt" wrong={@wrong} saved={@saved} />
      </form>
    </details>
    <.fixed />
    """
  end

  defp part(%{id: "level:" <> name} = assigns) do
    assigns = assign(assigns, l: Cascode.Environment.level(assigns.env, name))

    ~H"""
    <h2>{@l["level"]}</h2>
    <p>It {about(@l)}.</p>
    """
  end

  defp part(%{id: "action:" <> name} = assigns) do
    assigns = assign(assigns, name: name, a: assigns.env.actions[name])

    ~H"""
    <h2>{@name}</h2>
    <p :if={@a["about"]}>{@a["about"]}</p>
    <dl class="facts">
      <.fact name="What is done">{does(@a)}</.fact>
      <.fact name="A person's yes">{if @a["ask"], do: "waits for it", else: "not needed"}</.fact>
      <.fact :if={@a["do"] in ~w(tool http)} name="At most">{@a["limit"]["count"]} in {sec(@a["limit"]["ms"])} s</.fact>
    </dl>
    <.fixed />
    """
  end

  defp part(%{id: "agent:" <> name} = assigns) do
    assigns =
      assign(assigns,
        name: name,
        a: Cascode.Environment.level(assigns.env, "model")["agents"][name],
        set: assigns.settings["agent"]["agents"][name]
      )

    ~H"""
    <h2>{@name} <small>a helper of the model</small></h2>
    <p>{@a["about"]}</p>
    <.agent name={@name} set={@set} l={@a} wrong={@wrong} saved={@saved} />
    <dl class="facts">
      <.fact name="Model">
        {cond do
          @a["in_place"] -> "the one of whoever starts it, in the same conversation"
          @a["remote"] -> "its own, as an agent at #{@a["remote"]["socket"]}"
          true -> @a["model"] || "the one of whoever starts it"
        end}
      </.fact>
      <.fact :if={!@a["remote"]} name="Its tools">{tools(@a)}</.fact>
      <.fact :if={@a["files"]} name="Files">{@a["files"]["path"]}</.fact>
    </dl>
    <.fixed />
    """
  end

  defp part(assigns) do
    ~H"""
    <h2>{Enum.find(@map.parts, &(&1.id == @id)).title}</h2>
    <dl class="facts">
      <.fact :for={{name, value} <- facts_of(@id, Cascode.Environment.level(@env, "model"))} name={name}>{value}</.fact>
    </dl>
    <.fixed />
    """
  end

  defp facts_of("memory", %{"memory" => m}) do
    kept = if m["keep"] in [nil, false], do: "no", else: "yes, once it is quiet"

    [
      {"Graphboard", m["url"]},
      {"Its board", m["board"]},
      {"Looks in", Enum.join(m["boards"] || [m["board"]], ", ")},
      {"Comes with a message", "#{m["remind"] || 4} passages"},
      {"When it asks", "#{m["recall"] || 10} passages"},
      {"Keeps what is said", kept},
      {"Its key", if(m["key"], do: "in #{m["key"]}", else: "none")}
    ]
  end

  defp facts_of("files", %{"files" => f}) do
    [
      {"Folder", f["path"]},
      {"Never read", Enum.join([".env", ".git", ".ssh" | f["denied"] || []] |> Enum.uniq(), ", ")},
      {"What is in it", if(f["open"], do: "nothing private", else: "private")}
    ]
  end

  defp facts_of("server:" <> name, %{"servers" => all}) do
    s = all[name]

    [{"MCP server", s["url"]}, {"Its key", if(s["key"], do: "in #{s["key"]}", else: "none")}] ++
      for {tool, t} <- Enum.sort(s["tools"]),
          do: {tool, t["about"] <> if(t["sends"], do: " (sends what it is given outside)", else: "")}
  end

  defp facts_of("tools", l), do: [{"Given by the program", tools(l)}]

  defp tools(%{"tools" => []}), do: "none"
  defp tools(%{"tools" => tools}) when is_list(tools), do: Enum.join(tools, ", ")
  defp tools(_), do: "all that it has something behind"

  attr :name, :string, required: true
  slot :inner_block, required: true

  defp fact(assigns) do
    ~H"""
    <div>
      <dt>{@name}</dt>
      <dd>{render_slot(@inner_block)}</dd>
    </div>
    """
  end

  defp fixed(assigns) do
    ~H"""
    <p class="note">What it may do and reach is changed in the description, not here.</p>
    """
  end

  attr :name, :any, required: true, doc: "of a helper; nil for the agent itself"
  attr :set, :map, required: true
  attr :l, :map, required: true
  attr :wrong, :any, required: true
  attr :saved, :any, required: true

  # how it goes about its work; what is left empty is as the program or Cascode has it
  defp agent(assigns) do
    ~H"""
    <form id={"agent-form-#{@name}"} class="set" phx-submit="agent">
      <input :if={@name} type="hidden" name="name" value={@name} />
      <label :if={@name} class="tick"><input type="checkbox" name="on" value="true" checked={@set["on"]} /> On</label>
      <label class="whole">
        Prompt <textarea name="prompt" rows="8" phx-debounce="blur" placeholder="as it was given at the start">{@set["prompt"]}</textarea>
      </label>
      <label :if={!@l["in_place"] and !@l["remote"]}>
        Thinking <input type="text" name="thinking" value={@set["thinking"]} placeholder="as the model does" />
      </label>
      <label>Steps, at most <input type="number" name="steps" min="1" value={@set["steps"]} placeholder="20" /></label>
      <label>Tokens, at most <input type="number" name="tokens" min="1" value={@set["tokens"]} placeholder="200000" /></label>
      <label>Seconds, at most
      <input type="number" name="time_ms" min="0.001" step="any" value={sec(@set["time_ms"])} placeholder="900" /></label>
      <label>Characters of a result
      <input type="number" name="result_chars" min="1" value={@set["result_chars"]} placeholder="8000" /></label>
      <button type="submit">Save</button>
      <.word at={if @name, do: "agent:" <> @name, else: "agent"} wrong={@wrong} saved={@saved} />
    </form>
    """
  end

  attr :at, :string, required: true
  attr :wrong, :any, required: true
  attr :saved, :any, required: true

  # what came of a change, beside the button that made it
  defp word(assigns) do
    ~H"""
    <span :if={@saved == @at} class="note" role="status">Saved</span>
    <span :if={match?({at, _} when at == @at, @wrong)} class="bad" role="alert">{elem(@wrong, 1)}</span>
    """
  end

  attr :turns, :list, required: true
  attr :facts, :map, required: true
  attr :base, :string, required: true
  attr :asking, :list, required: true, doc: "the decisions whose action waits for a yes"

  defp events(assigns) do
    ~H"""
    <section class="card" id="events">
      <h2>Events, as they come</h2>
      <p :if={@turns == []} class="note">None yet. Try one.</p>
      <ol class="events">
        <li :for={t <- @turns} id={"event-#{t.id}"} class={t.state}>
          <div class="line">
            <strong>{t.text}</strong>
            <time datetime={t.at}>{ago(t.at)}</time>
          </div>
          <p :if={@facts[t.event] not in [nil, ""] and not Cascode.Session.Turn.person?(t)} class="note">
            {@facts[t.event]}
          </p>
          <p>
            <span :if={t.state == :answered}>
              <span class="tag">{level(t.tier)}</span> {t.action |> to_string() |> cut(80)}{sure(t.confidence)}
            </span>
            <span :if={t.state in [:waiting, :working]} class="doing">{t.doing || "waits"}…</span>
            <span :if={t.state == :interrupted}>Dropped: {t.why || "interrupted"}</span>
            <span :if={t.state == :failed}>No level answered{if t.why != "every tier abstained", do: ": #{t.why}"}</span>
            <span :if={t.decision in @asking}>· waits for your yes</span>
            <span :if={t.did} class={["did", t.did.state == :failed && "bad"]}>
              {did(t.did)}
            </span>
          </p>
          <details :if={t.tried != []} phx-mounted={JS.ignore_attributes(["open"])} id={"tried-#{t.id}"}>
            <summary>What each level said</summary>
            <.said_by levels={t.tried} />
            <.link :if={t.run} navigate={"#{@base}/runs/#{t.run}"}>The model's steps</.link>
          </details>
        </li>
      </ol>
    </section>
    """
  end

  attr :levels, :list, required: true

  defp said_by(assigns) do
    ~H"""
    <ul class="said">
      <li :for={l <- @levels}>
        <span class="tag">{level(l["tier"])}</span>
        <span :if={l["action"]}>{cut(l["action"], 200)}{sure(l["confidence"])}</span>
        <span :if={is_nil(l["action"])} class="note">{nothing(l)}</span>
      </li>
    </ul>
    """
  end

  defp nothing(%{"asked" => false}), do: "is not asked here, since it writes and costs"
  defp nothing(%{"blocked" => true}), do: "was not let answer"
  defp nothing(_), do: "does not know"

  attr :last, :list, required: true

  defp refused(assigns) do
    ~H"""
    <section class="card" id="refused">
      <h2>Not taken</h2>
      <p class="note">The last few since the start. They are written nowhere.</p>
      <ul>
        <li :for={r <- @last}><strong>{r.source}</strong> {r.why} <time datetime={r.at}>{ago(r.at)}</time></li>
      </ul>
    </section>
    """
  end

  attr :env, :any, required: true
  attr :pick, :any, required: true
  attr :filled, :map, required: true
  attr :tried, :any, required: true

  defp try_one(assigns) do
    kinds = kinds(assigns.env)
    one = List.keyfind(kinds, assigns.pick, 0)
    assigns = assign(assigns, kinds: kinds, one: one, fields: if(one, do: Fields.of(elem(one, 3)["data"]), else: []))

    ~H"""
    <section class="card" id="try">
      <h2>Try an event</h2>
      <form id="try-form" phx-change="fill" phx-submit="try">
        <label>
          What happens
          <select name="pick">
            <option :for={{key, source, type, _} <- @kinds} value={key} selected={key == @pick}>
              {type} from {source}
            </option>
          </select>
        </label>
        <div class="fields" id={"fields-#{:erlang.phash2(@pick)}"}>
          <label :for={f <- @fields}>
            <span>{f.name}{if f.required, do: " *"} <small>{f.about}</small></span>
            <select :if={f.kind == :choice} name={"field[#{f.path}]"}>
              <option value=""></option>
              <option :for={{c, text} <- f.choices} value={c} selected={@filled[f.path] == c}>{text}</option>
            </select>
            <input :if={f.kind == :number} type="number" step="any" name={"field[#{f.path}]"} value={@filled[f.path]} />
            <input :if={f.kind == :text} type="text" name={"field[#{f.path}]"} value={@filled[f.path]} />
            <textarea :if={f.kind == :json} rows="2" name={"field[#{f.path}]"}>{@filled[f.path]}</textarea>
          </label>
          <label :if={@one && elem(@one, 1) != "person"}>
            <span>subject <small>what it is about, if it says</small></span>
            <input type="text" name="field[subject]" value={@filled["subject"]} />
          </label>
        </div>
        <button type="submit" class="yes" name="how" value="ask">What would happen?</button>
        <button type="submit" name="how" value="send">Really send it</button>
      </form>
      <div :if={@tried} id="tried" role="status"><.outcome tried={@tried} env={@env} /></div>
    </section>
    """
  end

  attr :tried, :any, required: true
  attr :env, :any, required: true

  defp outcome(assigns) do
    ~H"""
    <p :if={@tried == :asking} class="doing">asking the levels…</p>
    <p :if={@tried == :sent}>Sent. It is at the top of the events.</p>
    <p :if={match?({:error, _}, @tried)} class="bad">It is not taken. {elem(@tried, 1)}</p>
    <div :if={match?({:ok, _}, @tried)}>
      <p><strong>{verdict(elem(@tried, 1))}</strong></p>
      <p :if={elem(@tried, 1)["off"]} class="bad">Its source is off now, so a real one is refused.</p>
      <.said_by levels={elem(@tried, 1)["levels"]} />
      <details id="kept" phx-mounted={JS.ignore_attributes(["open"])}>
        <summary>What would be written down of it</summary>
        <pre>{pretty(Map.drop(elem(@tried, 1)["event"], ~w(specversion id time)))}</pre>
      </details>
      <p class="note">Nothing was written and nothing was done.</p>
    </div>
    """
  end

  defp verdict(%{"decision" => nil}), do: "No level would answer, and nothing would be done."
  defp verdict(%{"decision" => %{"asked" => false}}), do: "No quicker level knows, so the model would be asked."

  defp verdict(%{"decision" => d, "action" => a}) do
    who = "The level #{level(d["tier"])} would answer: #{cut(d["action"], 200)}#{sure(d["confidence"])}."

    case a do
      nil -> who <> " There is no such action, so nothing would be done."
      %{"do" => "nothing"} -> who <> " Nothing would be done."
      %{"do" => "reply"} -> who
      %{"ask" => true} -> "#{who} Once you say yes: #{does(a)}."
      _ -> "#{who} Then: #{does(a)}."
    end
  end

  ## In words

  defp does(%{"do" => "http"} = a), do: "#{a["method"]} #{a["url"]}#{if a["key"], do: ", with the key in #{a["key"]}"}"
  defp does(%{"do" => "tool"} = a), do: "the tool #{a["tool"]}"
  defp does(%{"do" => "reply"}), do: "the answer goes back"
  defp does(%{"do" => "nothing"}), do: "nothing"

  defp from(%{"from" => "person"}), do: "a person's messages"
  defp from(%{"from" => "post"}), do: "events that another program sends"
  defp from(%{"from" => "actions"}), do: "what its own actions did"

  defp from(%{"from" => "timer", "at" => at} = s),
    do: "a timer, at #{at} #{if s["days"], do: "on " <> Enum.join(s["days"], ", "), else: "every day"}"

  defp from(%{"from" => "timer"} = s), do: "a timer, every #{sec(s["every_ms"])} s"
  defp from(%{"from" => "file"} = s), do: "#{s["path"]}, looked at every #{sec(s["every_ms"])} s"
  defp from(%{"from" => sort, "every_ms" => ms} = s) when sort == "web", do: "#{s["url"]}, looked at every #{sec(ms)} s"
  defp from(s), do: "#{s["from"]} #{s["url"]}"

  defp about(%{"level" => "cache"}), do: "knows what it was taught of the very same event"
  defp about(%{"level" => "rules"}), do: "says what to do when something holds"
  defp about(%{"level" => "nearest"}), do: "goes by the most alike of the cases it was taught"

  defp about(%{"level" => "skills"} = l),
    do: "goes through the steps of #{Enum.map_join(l["dirs"], ", ", &Path.basename/1)}"

  defp fields(nil), do: "any fields"

  defp fields(schema) do
    for f <- Fields.of(schema) do
      "#{String.replace_prefix(f.path, "data.", "")}#{if f.required, do: " *"} (#{f.about})"
    end
    |> Enum.join(", ")
  end

  @ops %{
    "eq" => "is",
    "ne" => "is not",
    "gt" => "is above",
    "lt" => "is below",
    "matches" => "matches",
    "in" => "is one of"
  }

  @doc "A condition of a rule in words."
  def words(%{"all" => []}), do: "always"
  def words(%{"all" => all}), do: Enum.map_join(all, " and ", &words/1)
  def words(%{"any" => any}), do: "(" <> Enum.map_join(any, " or ", &words/1) <> ")"
  def words(%{"not" => one}), do: "not (" <> words(one) <> ")"
  def words(%{"field" => field, "exists" => there}), do: "#{field} is #{if there, do: "there", else: "not there"}"

  def words(%{"field" => field} = c) do
    [{op, value}] = c |> Map.delete("field") |> Map.to_list()
    "#{field} #{@ops[op]} #{if is_binary(value), do: value, else: JSON.encode!(value)}"
  end

  defp did(%{state: :working}), do: "· being done…"
  defp did(%{state: :done, result: r}), do: "· done#{if r, do: " (#{cut(r, 80)})"}"
  defp did(%{state: :failed, result: r}), do: "· not done#{if r, do: ": #{cut(r, 120)}"}"

  defp sure(c) when is_number(c), do: " (#{round(c * 100)}%)"
  defp sure(_), do: ""
  defp sec(nil), do: nil
  defp sec(ms) when rem(ms, 1000) == 0, do: div(ms, 1000)
  defp sec(ms), do: ms / 1000
  defp cut(text, n), do: if(String.length(text) > n, do: String.slice(text, 0, n) <> "…", else: text)
end
