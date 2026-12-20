defmodule CascodeWeb.ChatLive do
  @moduledoc "The window on a conversation with a `Cascode.Session`."
  use Phoenix.LiveView
  import CascodeWeb.Components
  alias CascodeWeb.Feed
  alias Cascode.Session
  alias Phoenix.LiveView.JS

  @impl true
  def mount(_params, session, socket) do
    case Feed.join(socket, session) do
      :none -> {:ok, redirect(socket, to: "/")}
      socket -> {:ok, socket |> assign(draft: 0) |> assign(page_title: socket.assigns.title)}
    end
  end

  @impl true
  def handle_info(msg, socket), do: Feed.info(msg, socket)

  @impl true
  def handle_event("say", %{"text" => text}, socket) do
    text = String.trim(text)
    # a new number is a new, empty box
    socket = update(socket, :draft, &(&1 + 1))
    if text == "", do: {:noreply, socket}, else: Feed.call(socket, &Session.say(&1, text))
  end

  def handle_event("interrupt", _, socket), do: Feed.call(socket, &Session.interrupt/1)
  def handle_event("new", _, socket), do: Feed.call(socket, &Session.new/1)
  def handle_event("rate", params, socket), do: Feed.rate(socket, params)

  def handle_event("answer", %{"asked" => id, "yes" => yes}, socket) do
    case Integer.parse(id) do
      {id, ""} -> Feed.call(socket, &Session.answer(&1, id, yes == "true"))
      _ -> {:noreply, socket}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <.header base={@base} current={:chat} up={@up} title={@title}>
      <button :if={@turns != []} type="button" phx-click="new">New conversation</button>
    </.header>

    <main id="turns" phx-hook="Follow">
      <p :if={@turns == []} class="hint">Ask something. What it does shows here as it works.</p>
      <article :for={t <- @turns} id={"turn-#{t.id}"}>
        <div class={if t.source, do: "event", else: "you"}>{t.text}</div>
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
        <p :if={t.state == :interrupted} class="note">Interrupted.</p>
        <p :if={t.state == :failed} class="note bad" role="alert">No answer: {t.why}</p>
        <div :if={t.reply} class="reply"><.said text={t.reply} /></div>
        <footer :if={t.state == :answered}>
          <span>{seconds(t.took["ms"])} · {t.took["model"]}{if t.tier not in [nil, "system2"], do: " · #{t.tier}"}</span>
          <.rating turn={t} />
          <.link :if={t.run} navigate={@base <> "/runs/#{t.run}"}>Run</.link>
        </footer>
      </article>
    </main>

    <section :for={a <- @asking} class="asking" role="alertdialog" aria-label="The assistant asks">
      <.asking call={a} />
    </section>

    <form id="say" phx-submit="say">
      <textarea id={"text-#{@draft}"} name="text" rows="2" aria-label="Message" phx-hook="Write" placeholder={hint(@turns)}></textarea>
      <button type="submit">Send</button>
      <button :if={working?(@turns)} id="stop" type="button" phx-click="interrupt">Stop</button>
    </form>
    """
  end

  attr :call, :map, required: true

  @doc "A call that waits for a person's word."
  def asking(assigns) do
    ~H"""
    <p>It wants to use <strong>{@call.tool}</strong>:</p>
    <pre>{@call.arguments}</pre>
    <button type="button" class="yes" phx-click="answer" phx-value-asked={@call.id} phx-value-yes="true">Allow</button>
    <button type="button" phx-click="answer" phx-value-asked={@call.id} phx-value-yes="false">Refuse</button>
    """
  end

  defp working?(turns), do: Enum.any?(turns, &(&1.state in [:working, :waiting]))
  defp hint(turns), do: if(working?(turns), do: "Sending cuts in on what it is doing", else: "Message")
end
