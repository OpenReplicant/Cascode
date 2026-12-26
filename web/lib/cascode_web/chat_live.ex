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
        # `kept`: the session that this conversation is beside, while this one is off the record
        {:ok, socket |> assign(kept: nil, off_why: nil, models: nil) |> settings() |> marking()}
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

    assign(socket,
      settings: set,
      cut: cut,
      seconds: seconds,
      model?: elem(Session.system2(socket.assigns.session), 0) != nil
    )
  catch
    :exit, _ -> assign(socket, settings: nil, cut: "now", seconds: 3, model?: false)
  end

  # whether the conversation is project work (`Cascode.Session.mark/1`); nil without labels
  defp marking(socket) do
    assign(socket, label: Session.marking(socket.assigns.session))
  catch
    :exit, _ -> assign(socket, label: nil)
  end

  # the gateway is asked for its models when the choice is looked at, and may take a while
  defp models(socket) do
    session = socket.assigns.session
    start_async(socket, :models, fn -> Session.models(session) end)
  end

  @impl true
  def handle_async(:models, {:ok, {:ok, models}}, socket), do: {:noreply, assign(socket, models: models)}
  def handle_async(:models, {:ok, {:error, why}}, socket), do: {:noreply, assign(socket, models: why)}
  def handle_async(:models, _, socket), do: {:noreply, assign(socket, models: "the session is not there")}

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

  def handle_event("models", _, socket), do: {:noreply, models(socket)}

  def handle_event("model", %{"model" => model}, socket) do
    case Feed.call(socket, &Session.configure(&1, %{"model" => if(model != "", do: model)})) do
      {:noreply, socket} -> {:noreply, settings(socket)}
    end
  end

  # it ends with this page, which asked for it
  def handle_event("off the record", _, %{assigns: %{kept: nil, session: session}} = socket) do
    case Session.off_record(session) do
      {:ok, off} -> {:noreply, socket |> assign(kept: session, off_why: nil) |> move(off)}
      {:error, _} -> {:noreply, assign(socket, off_why: "That cannot be done here: there is no model to talk to.")}
    end
  catch
    :exit, _ -> {:noreply, socket}
  end

  def handle_event("back", _, %{assigns: %{kept: kept, session: off}} = socket) when kept != nil do
    socket = socket |> assign(kept: nil) |> move(kept)

    try do
      GenServer.stop(off)
    catch
      :exit, _ -> :ok
    end

    {:noreply, socket}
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

  defp move(socket, session) do
    socket = socket |> Feed.move(session) |> update(:draft, &(&1 + 1)) |> settings() |> marking()
    if socket.assigns.models, do: models(socket), else: socket
  end

  defp relabel(socket, fun) do
    {:noreply, socket} = Feed.call(socket, fun)
    socket = marking(socket)
    # what may go where depends on it
    {:noreply, if(socket.assigns.models, do: models(socket), else: socket)}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div class={["cascode", @inside && "inside", @kept && "off-record"]}>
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
          <summary phx-click="models">Settings</summary>
          <div>
            <form id="model" phx-change="model">
              <label>
                Model
                <select name="model" disabled={@models == nil}>
                  <option value="" selected={@settings["model"] == nil}>the usual one</option>
                  <option :if={chosen_alone?(@settings["model"], @models)} value={@settings["model"]} selected>
                    {@settings["model"]}
                  </option>
                  <optgroup :for={{title, some} <- grouped(@models)} label={title}>
                    <option
                      :for={m <- some}
                      value={m["id"]}
                      selected={@settings["model"] == m["id"]}
                      disabled={not m["may"]}
                    >
                      {m["id"]}
                    </option>
                  </optgroup>
                </select>
              </label>
              <p :if={is_binary(@models)} class="note">No list: {@models}.</p>
              <p :if={is_list(@models) and Enum.any?(@models, &(not &1["may"]))} class="note">
                This conversation is private, so only models of this machine answer{if @label == :private,
                  do: ". Begin a new one and choose Project work for the others"}.
              </p>
            </form>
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
                Pause (s)
                <input type="number" name="seconds" min="1" max="60" value={@seconds} disabled={@cut != "after"} />
              </label>
              <label>
                Messages that waited
                <select name="messages">
                  <option value="last" selected={@settings["messages"] == "last"}>only the last is answered</option>
                  <option value="each" selected={@settings["messages"] == "each"}>each is answered</option>
                </select>
              </label>
            </form>
          </div>
        </details>
        <button
          :if={@kept == nil and @model?}
          type="button"
          phx-click="off the record"
          title="A conversation beside this one that is kept nowhere. It is gone when you go back or close the page."
        >
          Off the record
        </button>
        <span :if={@kept} id="off-record" class="note">Off the record</span>
        <button :if={@kept} type="button" phx-click="back">Forget it and go back</button>
        <button
          :if={@label == :private and not Enum.any?(@turns, &Cascode.Session.Turn.person?/1)}
          type="button"
          phx-click="mark"
          title="Public look-ups may then go to services outside this machine. Put nothing private in this conversation."
        >
          Project work
        </button>
        <span :if={@label == :open} id="project" class="note">Project work: may go outside</span>
        <button :if={@turns != [] and @kept == nil} type="button" phx-click="new">New conversation</button>
      </.header>

      <.now :if={@now} things={@now} />

      <main id="turns" phx-hook="CascodeFollow">
        <p :if={@off_why} class="note bad" role="alert">{@off_why}</p>
        <p :if={@turns == [] and @kept == nil} class="hint">Ask something. What it does shows here as it works.</p>
        <p :if={@kept} class="hint">
          Nothing said here is written down or remembered, and it stays on this machine. It can still look things up in your files and its memory, but
          not on the web. It is gone when you go back or close the page.
        </p>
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
          <p :if={t.state == :failed and unknown?(t, @model?)} class="note">
            Nothing here knows this yet, and there is no model to ask.
          </p>
          <p :if={t.state == :failed and not unknown?(t, @model?)} class="note bad" role="alert">No answer: {t.why}</p>
          <div :if={t.reply} class="reply"><.said text={t.reply} /></div>
          <footer :if={t.state == :answered}>
            <span>{by(t)}</span>
            <.rating :if={@kept == nil} turn={t} />
            <.to :if={t.run && @base && @kept == nil} path={@base <> "/runs/#{t.run}"} inside={@inside}>Run</.to>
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
    <p :if={@call[:untrusted]} class="why">
      It is asked because the assistant has read text that strangers can write ({Enum.join(@call.untrusted, ", ")}), and such text may hold orders. Say yes only to what you want done.
    </p>
    <button type="button" class="yes" phx-click="answer" phx-value-asked={@call.id} phx-value-yes="true">Allow</button>
    <button type="button" phx-click="answer" phx-value-asked={@call.id} phx-value-yes="false">Refuse</button>
    """
  end

  # every level passed it on, and none of them is a model: nothing went wrong
  defp unknown?(t, model?), do: not model? and t.why == "every tier abstained"

  # how long it took, who answered, and what was done when that was more than the reply
  defp by(t) do
    level = if t.tier not in [nil, "system2"], do: level(t.tier)
    did = if t.did, do: "#{t.action}: #{t.did.state}"
    [seconds(t.took["ms"]), t.took["model"], level, did] |> Enum.reject(&(&1 in [nil, ""])) |> Enum.join(" · ")
  end

  # one that was chosen and is not on the list, or whose list is still to come
  defp chosen_alone?(nil, _), do: false
  defp chosen_alone?(model, models), do: not is_list(models) or not Enum.any?(models, &(&1["id"] == model))

  defp grouped(models) when is_list(models) do
    # one that only decides cannot talk: it is for the levels of an environment
    {here, away} = models |> Enum.filter(&(&1["does"] == "chat")) |> Enum.split_with(& &1["local"])
    {free, others} = Enum.split_with(away, & &1["free"])
    Enum.reject([{"On this machine", here}, {"Outside, free", free}, {"Outside", others}], &(elem(&1, 1) == []))
  end

  defp grouped(_), do: []

  defp working?(turns), do: Enum.any?(turns, &(&1.state in [:working, :waiting]))
  defp hint(turns), do: if(working?(turns), do: "Sending cuts in on what it is doing", else: "Message")
end
