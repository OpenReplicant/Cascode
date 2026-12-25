defmodule CascodeWeb.EnvironmentLive do
  @moduledoc """
  One environment: how it is doing, its events as they come with what was decided and by which level, a form to try one,
  what it senses, does and forgets, and the settings that may change while it runs. What it may do, where to, what is written
  down and what waits for a yes are shown and not changed here: those are changed in the description.
  """
  use Phoenix.LiveView
  import CascodeWeb.Components
  alias Cascode.Session
  alias CascodeWeb.{Feed, Fields}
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
          tried: nil
        }

        {:ok, socket |> assign(first) |> assign(page_title: socket.assigns.title) |> look() |> facts()}
    end
  end

  defp look(socket) do
    s = socket.assigns.session
    env = socket.assigns.env || Feed.known(s)
    pick = socket.assigns.pick || (env && env |> kinds() |> List.first() |> then(&(&1 && elem(&1, 0))))

    assign(socket,
      env: env,
      pick: pick,
      stats: Session.stats(s),
      settings: Session.settings(s),
      chosen: Session.chosen(s)
    )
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
    {:noreply, facts(socket)}
  end

  @impl true
  def handle_event("answer", %{"asked" => id, "yes" => yes}, socket) do
    case Integer.parse(id) do
      {id, ""} -> Feed.call(socket, &Session.answer(&1, id, yes == "true"))
      _ -> {:noreply, socket}
    end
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

        <div class="columns">
          <div>
            <.events turns={shown(@turns)} facts={@facts} base={@base} asking={Enum.map(@asking, & &1[:decision])} />
            <.refused :if={@stats.refused.last != []} last={@stats.refused.last} />
          </div>
          <div>
            <.try_one env={@env} pick={@pick} filled={@filled} tried={@tried} />
            <section class="card" id="levels">
              <h2>Levels</h2>
              <p class="note">Asked in this order. The first that answers decides.</p>
              <.shares stats={@stats} levels={Enum.map(@env.levels, & &1["level"])} />
              <ol class="levels">
                <li :for={l <- @env.levels}>
                  <strong>{l["level"]}</strong> {about(l)}
                  <ul :if={l["level"] == "rules"}>
                    <li :for={r <- @settings["rules"]}>{words(r["when"])} → <strong>{r["action"]}</strong></li>
                  </ul>
                </li>
              </ol>
            </section>
          </div>
        </div>

        <section class="card" id="senses">
          <h2>What it senses</h2>
          <article :for={{{name, s}, i} <- Enum.with_index(Enum.sort(@env.senses))}>
            <h3>{name} <small>{from(s)}</small></h3>
            <p :if={s["about"]}>{s["about"]}</p>
            <ul>
              <li :for={{type, t} <- Enum.sort(s["types"])}>
                <code>{type}</code> {t["about"]}
                <span class="note">{fields(t["data"])}</span>
              </li>
            </ul>
            <p :if={s["forget"] != []}>Never written down: <code :for={f <- s["forget"]}>{f}</code></p>
            <p :if={s["digest"] != []}>Written down as a digest: <code :for={f <- s["digest"]}>{f}</code></p>
            <form :if={set = @settings["senses"][name]} id={"sense-#{i}"} class="row" phx-submit="sense">
              <input type="hidden" name="source" value={name} />
              <label><input type="checkbox" name="on" value="true" checked={set["on"]} /> On</label>
              <label>At most <input type="number" name="count" min="1" value={set["limit"]["count"]} /></label>
              <label>in <input type="number" name="seconds" min="0.001" step="any" value={sec(set["limit"]["ms"])} /> s</label>
              <label>Too old after
              <input type="number" name="age" min="0.001" step="any" value={sec(set["age_ms"])} placeholder="never" />
              s</label>
              <button type="submit">Save</button>
              <.word at={name} wrong={@wrong} saved={@saved} />
            </form>
          </article>
        </section>

        <section class="card" id="actions">
          <h2>What it does</h2>
          <p class="note">
            This, the addresses, what is written down and what waits for a yes are changed in the description, not here.
          </p>
          <div class="scroll">
            <table>
              <thead>
                <tr>
                  <th>Action</th><th>What is done</th><th>A person's yes</th><th>At most</th>
                </tr>
              </thead>
              <tbody>
                <tr :for={{name, a} <- Enum.sort(@env.actions)}>
                  <td>{name}</td>
                  <td class="wrap">{does(a)} <span class="note">{a["about"]}</span></td>
                  <td>{if a["ask"], do: "waits for it", else: "not needed"}</td>
                  <td>{if a["do"] in ~w(tool http), do: "#{a["limit"]["count"]} in #{sec(a["limit"]["ms"])} s"}</td>
                </tr>
              </tbody>
            </table>
          </div>
        </section>

        <section class="card" id="settings">
          <h2>Settings</h2>
          <p class="note">They hold from the next event on, also after a restart. Each change is in the ledger.</p>
          <p :if={@chosen == %{}} id="unchanged">All is as the description says.</p>
          <p :if={@chosen != %{}} id="changed">
            Changed since:
            <span :for={{name, _} <- @chosen}>
              {name} <button type="button" phx-click="reset" phx-value-name={name}>Back to the description</button>
            </span>
          </p>
          <details :if={@settings["rules"]} id="rules" phx-mounted={JS.ignore_attributes(["open"])}>
            <summary>Rules</summary>
            <form phx-submit="json">
              <input type="hidden" name="name" value="rules" />
              <textarea name="value" rows="12" aria-label="The rules, as JSON" spellcheck="false" phx-debounce="blur">{pretty(@settings["rules"])}</textarea>
              <button type="submit">Save the rules</button>
              <.word at="rules" wrong={@wrong} saved={@saved} />
            </form>
          </details>
          <details :if={Cascode.Environment.level(@env, "model")} id="cutting" phx-mounted={JS.ignore_attributes(["open"])}>
            <summary>What cuts in on the model</summary>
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
        </section>
      </div>
    </div>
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
  defp from(%{"from" => "timer"} = s), do: "a timer, every #{sec(s["every_ms"])} s"
  defp from(%{"from" => "file"} = s), do: "#{s["path"]}, looked at every #{sec(s["every_ms"])} s"
  defp from(%{"from" => sort, "every_ms" => ms} = s) when sort == "web", do: "#{s["url"]}, looked at every #{sec(ms)} s"
  defp from(s), do: "#{s["from"]} #{s["url"]}"

  defp about(%{"level" => "cache"}), do: "knows what it was taught of the very same event"
  defp about(%{"level" => "rules"}), do: "say what to do when something holds"
  defp about(%{"level" => "nearest"}), do: "goes by the most alike of the cases it was taught"

  defp about(%{"level" => "skills"} = l),
    do: "go through the steps of #{Enum.map_join(l["dirs"], ", ", &Path.basename/1)}"

  defp about(%{"level" => "model"} = l), do: "is asked what no other knows#{if l["model"], do: ": #{l["model"]}"}"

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
