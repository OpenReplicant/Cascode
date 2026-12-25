defmodule CascodeWeb.ChatLive do
  @moduledoc """
  The window on a conversation with a `Cascode.Session`.

  It can also be drawn inside another LiveView, with `Phoenix.Component.live_render/3` and the session of
  `CascodeWeb.beside/2`: then it leaves its name and the way to its other pages to the page around it, takes its colours, and fits a narrow place.
  """
  use Phoenix.LiveView
  import CascodeWeb.Components
  alias CascodeWeb.Feed
  alias Cascode.Session
  alias Phoenix.LiveView.JS

  @impl true
  def mount(params, session, socket) do
    case Feed.join(socket, params, session) do
      {:none, path} ->
        {:ok, redirect(socket, to: path)}

      socket ->
        socket = assign(socket, draft: 0, page_title: socket.assigns.title, inside: socket.parent_pid != nil)
        {:ok, socket |> settings() |> marking()}
    end
  end

  @person %{"exact" => %{"source" => "person", "type" => "message"}}

  # how a person's message cuts in: the first rule for messages, of the session's settings
  defp settings(socket) do
    set = Session.settings(socket.assigns.session)
    message = %{"source" => "person", "type" => "message"}
    rule = Enum.find(set["interrupt"], &Cascode.Event.Filter.matches?(&1["filter"], message))

    {cut, seconds} =
      case rule && rule["cut_in"] do
        0 -> {"now", 3}
        ms when is_integer(ms) -> {"after", max(div(ms, 1000), 1)}
        _ -> {"never", 3}
      end

    assign(socket, settings: set, cut: cut, seconds: seconds)
  catch
    :exit, _ -> assign(socket, settings: nil, cut: "now", seconds: 3)
  end

  # whether the conversation is project work (`Cascode.Session.mark/1`); nil without labels
  defp marking(socket) do
    assign(socket, label: Session.marking(socket.assigns.session))
  catch
    :exit, _ -> assign(socket, label: nil)
  end

  # something private may come in with any change, and ends it
  @impl true
  def handle_info(msg, socket) do
    {:noreply, socket} = Feed.info(msg, socket)
    {:noreply, marking(socket)}
  end

  @impl true
  def handle_event("say", %{"text" => text}, socket) do
    text = String.trim(text)
    # a new number is a new, empty box
    socket = update(socket, :draft, &(&1 + 1))
    if text == "", do: {:noreply, socket}, else: Feed.call(socket, &Session.say(&1, text))
  end

  # the page's choices take the place of the rules for messages; the rules for other sources stay
  def handle_event("settings", params, socket) do
    seconds = with {n, ""} <- Integer.parse(params["seconds"] || ""), true <- n in 1..60, do: n, else: (_ -> 3)

    cut_in =
      case params["cut"] do
        "now" -> 0
        "after" -> seconds * 1000
        _ -> "never"
      end

    others = Enum.reject(socket.assigns.settings["interrupt"], &(&1["filter"] == @person))
    set = %{"interrupt" => [%{"filter" => @person, "cut_in" => cut_in} | others], "messages" => params["messages"]}

    case Feed.call(socket, &Session.configure(&1, set)) do
      {:noreply, socket} -> {:noreply, settings(socket)}
    end
  end

  def handle_event("interrupt", _, socket), do: Feed.call(socket, &Session.interrupt/1)
  def handle_event("new", _, socket), do: relabel(socket, &Session.new/1)
  # only from this button: a person's act, never a model's
  def handle_event("mark", _, socket), do: relabel(socket, &Session.mark/1)
  def handle_event("rate", params, socket), do: Feed.rate(socket, params)

  def handle_event("answer", %{"asked" => id, "yes" => yes}, socket) do
    case Integer.parse(id) do
      {id, ""} -> Feed.call(socket, &Session.answer(&1, id, yes == "true"))
      _ -> {:noreply, socket}
    end
  end

  defp relabel(socket, fun) do
    {:noreply, socket} = Feed.call(socket, fun)
    {:noreply, marking(socket)}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div class={["cascode", @inside && "inside"]}>
      <.header
        base={@base}
        chat={@chat}
        environment={@environment}
        environments={@environments}
        current={:chat}
        up={@up}
        title={@title}
        inside={@inside}
      >
        <details :if={@settings} id="settings" class="settings" phx-mounted={JS.ignore_attributes(["open"])}>
          <summary>Interrupting</summary>
          <form id="interrupting" phx-change="settings">
            <label>
              A message cuts in
              <select name="cut">
                <option value="now" selected={@cut == "now"}>at once</option>
                <option value="after" selected={@cut == "after"}>after a pause</option>
                <option value="never" selected={@cut == "never"}>never: it waits</option>
              </select>
            </label>
            <label>
              Pause (s) <input type="number" name="seconds" min="1" max="60" value={@seconds} disabled={@cut != "after"} />
            </label>
            <label>
              Messages that waited
              <select name="messages">
                <option value="last" selected={@settings["messages"] == "last"}>only the last is answered</option>
                <option value="each" selected={@settings["messages"] == "each"}>each is answered</option>
              </select>
            </label>
          </form>
        </details>
        <button
          :if={@label == :private and not Enum.any?(@turns, &Cascode.Session.Turn.person?/1)}
          type="button"
          phx-click="mark"
          title="Public look-ups may then go to services outside this machine. Put nothing private in this conversation."
        >
          Project work
        </button>
        <span :if={@label == :open} id="project" class="note">Project work: may go outside</span>
        <button :if={@turns != []} type="button" phx-click="new">New conversation</button>
      </.header>

      <.now :if={@now} things={@now} />

      <main id="turns" phx-hook="CascodeFollow">
        <p :if={@turns == []} class="hint">Ask something. What it does shows here as it works.</p>
        <article :for={t <- @turns} id={"turn-#{t.id}"}>
          <div class={if Cascode.Session.Turn.person?(t), do: "you", else: "event"}>{t.text}</div>
          <.steps :if={t.state == :working} steps={t.steps} results={false} />
          <details
            :if={t.steps != [] and t.state != :working}
            id={"steps-#{t.id}"}
            class="steps"
            phx-mounted={JS.ignore_attributes(["open"])}
          >
            <summary>{length(t.steps)} {if length(t.steps) == 1, do: "step", else: "steps"}</summary>
            <.steps steps={t.steps} results />
          </details>
          <div :if={t.state in [:working, :interrupted] and t.said} class="reply"><.said text={t.said} /></div>
          <p :if={t.state == :working} class="doing">{if @asking == [], do: t.doing, else: "waiting for your word"}…</p>
          <p :if={t.state == :waiting} class="doing">next…</p>
          <p :if={t.state == :interrupted} class="note">
            {if t.why == "too old", do: "Dropped: it was too old.", else: "Interrupted."}
          </p>
          <p :if={t.state == :failed} class="note bad" role="alert">No answer: {t.why}</p>
          <div :if={t.reply} class="reply"><.said text={t.reply} /></div>
          <footer :if={t.state == :answered}>
            <span>{by(t)}</span>
            <.rating turn={t} />
            <.to :if={t.run && @base} path={@base <> "/runs/#{t.run}"} inside={@inside}>Run</.to>
          </footer>
        </article>
      </main>

      <section :for={a <- @asking} class="asking" role="alertdialog" aria-label="The assistant asks">
        <.asking call={a} />
      </section>

      <form id="say" phx-submit="say">
        <textarea
          id={"text-#{@draft}"}
          name="text"
          rows="2"
          aria-label="Message"
          phx-hook="CascodeWrite"
          placeholder={hint(@turns)}
        ></textarea>
        <button type="submit">Send</button>
        <button :if={working?(@turns)} id="stop" type="button" phx-click="interrupt">Stop</button>
      </form>
    </div>
    """
  end

  attr :things, :list, required: true, doc: "what is active, the most active first"

  @doc "What is active now (`Cascode.Now`), as it changes."
  def now(assigns) do
    ~H"""
    <section id="now" class="now" aria-label="Active now">
      <h2>Active now</h2>
      <p :if={@things == []}>nothing yet</p>
      <ol :if={@things != []}>
        <li :for={t <- @things} title={t[:title]}>
          {t.name} <small>{t.type}</small>
          <meter min="0" max="1" value={Float.round(t.activation, 2)}>{round(t.activation * 100)}%</meter>
        </li>
      </ol>
    </section>
    """
  end

  attr :call, :map, required: true

  @doc "A call, or an action, that waits for a person's word."
  def asking(assigns) do
    ~H"""
    <p>It wants to {if @call[:decision], do: "do", else: "use"} <strong>{@call.tool}</strong>:</p>
    <pre>{@call.arguments}</pre>
    <button type="button" class="yes" phx-click="answer" phx-value-asked={@call.id} phx-value-yes="true">Allow</button>
    <button type="button" phx-click="answer" phx-value-asked={@call.id} phx-value-yes="false">Refuse</button>
    """
  end

  # how long it took, who answered, and what was done when that was more than the reply
  defp by(t) do
    level = if t.tier not in [nil, "system2"], do: t.tier
    did = if t.did, do: "#{t.action}: #{t.did.state}"
    [seconds(t.took["ms"]), t.took["model"], level, did] |> Enum.reject(&(&1 in [nil, ""])) |> Enum.join(" · ")
  end

  defp working?(turns), do: Enum.any?(turns, &(&1.state in [:working, :waiting]))
  defp hint(turns), do: if(working?(turns), do: "Sending cuts in on what it is doing", else: "Message")
end
