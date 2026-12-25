defmodule CascodeWeb.EnvironmentsLive do
  @moduledoc "The environments that run here, and how each is doing."
  use Phoenix.LiveView
  import CascodeWeb.Components
  alias Cascode.{Environment, Session}
  alias CascodeWeb.Feed

  @every 2_000

  @impl true
  def mount(_params, %{"cascode" => %{"environments" => all, "base" => base, "title" => title}}, socket) do
    if connected?(socket), do: Process.send_after(self(), :look, @every)
    {:ok, socket |> assign(all: all, base: base, title: title, page_title: title) |> look()}
  end

  @impl true
  def handle_info(:look, socket) do
    Process.send_after(self(), :look, @every)
    {:noreply, look(socket)}
  end

  def handle_info(_, socket), do: {:noreply, socket}

  defp look(socket) do
    rows =
      for {name, server} <- socket.assigns.all do
        with %Environment{} = env <- Feed.known(server), %{} = now <- now(server) do
          path = "#{socket.assigns.base}/#{name}"
          first = if Environment.person?(env), do: path <> "/chat", else: path
          Map.merge(now, %{name: name, env: env, path: path, first: first})
        else
          _ -> %{name: name, env: nil}
        end
      end

    assign(socket, rows: rows)
  end

  defp now(server) do
    %{stats: Session.stats(server), asking: length(Session.view(server).asking), chosen: Session.chosen(server)}
  catch
    :exit, _ -> nil
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div class="cascode">
      <header>
        <h1>{@title}</h1>
        <span class="up on">{length(@rows)} described, {Enum.count(@rows, & &1.env)} running</span>
      </header>
      <div class="page wide">
        <p class="hint start">
          An environment is what a loop senses, what it may do and which levels answer, described in one file.
        </p>
        <section :for={r <- @rows} id={"environment-#{r.name}"} class="card">
          <h2 :if={r.env}><.link navigate={r.first}>{r.env.title}</.link></h2>
          <h2 :if={is_nil(r.env)}>{r.name}</h2>
          <p :if={is_nil(r.env)} class="bad">Not answering. It is looked for again every 2 s.</p>
          <div :if={r.env}>
            <p>{r.env.about}</p>
            <.numbers stats={r.stats} asking={r.asking} />
            <.shares stats={r.stats} levels={Enum.map(r.env.levels, & &1["level"])} />
            <p class="links">
              <.link :if={r.first != r.path} navigate={r.first}>Chat</.link>
              <.link navigate={r.path}>What it senses and does</.link>
              <.link navigate={r.path <> "/design"}>Design</.link>
              <.link navigate={r.path <> "/decisions"}>Decisions</.link>
              <span :if={r.chosen != %{}} class="note">Changed since the start: {r.chosen |> Map.keys() |> Enum.join(", ")}</span>
            </p>
          </div>
        </section>
      </div>
    </div>
    """
  end
end
