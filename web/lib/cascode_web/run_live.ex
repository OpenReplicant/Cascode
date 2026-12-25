defmodule CascodeWeb.RunLive do
  @moduledoc "A turn's run as a tree of its steps, as they happen."
  use Phoenix.LiveView
  import CascodeWeb.Components
  alias CascodeWeb.Feed
  alias Cascode.Session

  @impl true
  def mount(%{"run" => run} = params, session, socket) do
    case Feed.join(socket, params, session) do
      {:none, path} ->
        {:ok, redirect(socket, to: path)}

      socket ->
        run = with {n, ""} <- Integer.parse(run), do: n
        {:ok, assign(socket, page_title: socket.assigns.title, run: run, entries: %{})}
    end
  end

  @impl true
  def handle_info({:entry, seq, text}, socket), do: {:noreply, update(socket, :entries, &Map.put(&1, seq, text))}
  def handle_info(msg, socket), do: Feed.info(msg, socket)

  @impl true
  def handle_event("entry", %{"seq" => seq}, socket) do
    with {seq, ""} <- Integer.parse(seq) do
      if socket.assigns.entries[seq] do
        {:noreply, update(socket, :entries, &Map.delete(&1, seq))}
      else
        Feed.call(socket, fn server ->
          text = server |> Session.entry(seq) |> pretty()
          send(self(), {:entry, seq, text})
        end)
      end
    else
      _ -> {:noreply, socket}
    end
  end

  def handle_event(_, _, socket), do: {:noreply, socket}

  @impl true
  def render(assigns) do
    assigns = assign(assigns, turn: Enum.find(assigns.turns, &(&1.run == assigns.run)))

    ~H"""
    <div class="cascode">
      <.header
        base={@base}
        chat={@chat}
        environment={@environment}
        environments={@environments}
        current={:none}
        up={@up}
        title={@title}
      />
      <div class="page">
        <p :if={is_nil(@turn)}>
          There is no run {if is_integer(@run), do: @run, else: "like that"} in this conversation.
          <.link navigate={@chat || @environment}>Back to the {if @chat, do: "chat", else: "environment"}</.link>
        </p>
        <div :if={@turn}>
          <h2>{@turn.text}</h2>
          <p class="note">
            {@turn.state} · {seconds(@turn.took["ms"])} · {@turn.took["tokens"]} tokens
            <.link navigate={@chat || @environment}>{if @chat, do: "Chat", else: "Environment"}</.link>
          </p>
          <p :if={@turn.steps == []} class="hint">No steps yet.</p>
          <.steps steps={@turn.steps} detail results total={max(total(@turn), 1)} entries={@entries} />
        </div>
      </div>
    </div>
    """
  end

  defp total(turn), do: turn.took["ms"] || turn.steps |> Enum.map(&(&1.ms || 0)) |> Enum.sum()
end
