defmodule CascodeWeb.EnvironmentsLive do
  @moduledoc """
  The environments that run here, and how each is doing. With `CascodeWeb`'s option `:today` it is the page Today: before them, what waits for a
  person's yes, here and elsewhere, what went wrong in the last day, and the newest thing each environment said by itself in that time.
  """
  use Phoenix.LiveView
  import CascodeWeb.Components
  alias Cascode.{Environment, Session}
  alias Cascode.Session.Turn
  alias CascodeWeb.Feed

  @every 2_000
  # how often the lists of other programs are asked, and how long one may take
  @ask 30_000
  @most 10_000
  @day 86_400

  @impl true
  def mount(_params, %{"cascode" => %{"environments" => all, "base" => base, "title" => title}}, socket) do
    today = Application.get_env(:cascode_web, :today)
    title = if today, do: "Today", else: title
    socket = assign(socket, all: all, base: base, title: title, page_title: title, today: today, lists: %{})

    if connected?(socket) do
      Process.send_after(self(), :look, @every)
      if today, do: send(self(), :ask)
    end

    {:ok, look(socket)}
  end

  @impl true
  def handle_info(:look, socket) do
    Process.send_after(self(), :look, @every)
    {:noreply, look(socket)}
  end

  # each list by itself, so that one that is slow or fails holds up no other
  def handle_info(:ask, socket) do
    Process.send_after(self(), :ask, @ask)

    {:noreply,
     Enum.reduce(socket.assigns.today, socket, fn {name, list}, socket ->
       start_async(socket, {:list, name}, fn -> ask(list) end)
     end)}
  end

  def handle_info(_, socket), do: {:noreply, socket}

  @impl true
  def handle_async({:list, name}, {:ok, answer}, socket),
    do: {:noreply, assign(socket, lists: Map.put(socket.assigns.lists, name, answer))}

  def handle_async({:list, name}, {:exit, _}, socket),
    do: {:noreply, assign(socket, lists: Map.put(socket.assigns.lists, name, :error))}

  # why it failed is not shown: it may say more than this page should, such as a key in an address
  defp ask(list) do
    task = Task.async(fn -> try(do: list.(), catch: (_, _ -> :error)) end)

    case Task.yield(task, @most) || Task.shutdown(task, :brutal_kill) do
      {:ok, {:ok, items}} when is_list(items) -> for %{text: text} = i when is_binary(text) <- items, do: item(i)
      _ -> :error
    end
  end

  defp item(i), do: %{text: i.text, at: time(i[:at]), wrong: i[:wrong] == true, url: if(web?(i[:url]), do: i.url)}

  defp web?(url), do: is_binary(url) and String.starts_with?(url, ["http://", "https://"])

  defp time(at) when is_binary(at), do: if(match?({:ok, _, _}, DateTime.from_iso8601(at)), do: at)
  defp time(_), do: nil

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
    view = Session.view(server)
    recent = Enum.filter(view.turns, &recent?(&1.at))

    %{
      stats: Session.stats(server),
      asks: view.asking,
      asking: length(view.asking),
      chosen: Session.chosen(server),
      failed: Enum.filter(recent, &(&1.state == :failed and &1.why != "every tier abstained")),
      said: recent |> Enum.filter(&(&1.state == :answered and not Turn.person?(&1) and said?(&1.reply))) |> List.last()
    }
  catch
    :exit, _ -> nil
  end

  defp said?(reply), do: is_binary(reply) and String.trim(reply) != ""

  defp recent?(nil), do: false

  defp recent?(at) do
    {:ok, at, _} = DateTime.from_iso8601(at)
    DateTime.diff(DateTime.utc_now(), at) < @day
  end

  defp nothing?(rows, today, lists),
    do:
      Enum.all?(rows, &(&1[:asks] in [nil, []])) and
        Enum.all?(today, fn {name, _} -> is_list(lists[name]) and Enum.all?(lists[name], & &1.wrong) end)

  defp wrong?(rows, lists),
    do:
      Enum.any?(rows, &(&1[:failed] not in [nil, []])) or
        Enum.any?(lists, fn {_, list} -> is_list(list) and Enum.any?(list, & &1.wrong) end)

  attr :rows, :list, required: true
  attr :today, :list, required: true
  attr :lists, :map, required: true

  defp today(assigns) do
    ~H"""
    <section id="for-you" class="card">
      <h2>Waiting for your yes</h2>
      <p :if={nothing?(@rows, @today, @lists)}>Nothing.</p>
      <ul>
        <%= for r <- @rows, a <- r[:asks] || [] do %>
          <li>
            <.link navigate={r.first}>{r.env.title} wants to {if a[:decision], do: "do", else: "use"} {a.tool}</.link>
          </li>
        <% end %>
        <%= for {name, _} <- @today, list = @lists[name], is_list(list), i <- list, not i.wrong do %>
          <li>
            <a :if={i.url} href={i.url} target="_blank" rel="noreferrer">{i.text}</a><span :if={!i.url}>{i.text}</span>
            <span class="note">{name}<span :if={i.at}>, {ago(i.at)}</span></span>
          </li>
        <% end %>
      </ul>
      <p :for={{name, _} <- @today} :if={@lists[name] == :error} class="bad">
        {name} could not be asked. It is tried again every 30 s.
      </p>
      <p :for={{name, _} <- @today} :if={is_nil(@lists[name])} class="note">Asking {name}…</p>
    </section>
    <section :if={wrong?(@rows, @lists)} id="went-wrong" class="card">
      <h2>Went wrong</h2>
      <ul>
        <%= for {name, _} <- @today, list = @lists[name], is_list(list), i <- list, i.wrong do %>
          <li>
            <a :if={i.url} href={i.url} target="_blank" rel="noreferrer">{i.text}</a><span :if={!i.url}>{i.text}</span>
            <span class="note">{name}<span :if={i.at}>, {ago(i.at)}</span></span>
          </li>
        <% end %>
        <%= for r <- @rows, t <- r[:failed] || [] do %>
          <li>
            <.link navigate={r.path <> "/decisions"}>{r.env.title}: {String.slice(t.text, 0, 120)}</.link>
            <span class="note">{ago(t.at)}</span>
          </li>
        <% end %>
      </ul>
    </section>
    <section :for={r <- @rows} :if={r[:said]} id={"said-#{r.name}"} class="card">
      <h2><.link navigate={r.first}>{r.env.title}</.link> <small class="note">{ago(r.said.at)}</small></h2>
      <div class="reply"><.said text={r.said.reply} /></div>
    </section>
    """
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
        <.today :if={@today} rows={@rows} today={@today} lists={@lists} />
        <h2 :if={@today}>Environments</h2>
        <p class="hint start">
          An environment is what an assistant or watcher senses, may do, and who decides, described in one file.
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
              <.link navigate={r.path}>Environment</.link>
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
