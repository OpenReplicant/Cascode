defmodule CascodeWeb.DecisionsLive do
  @moduledoc "The turns of the conversation as decisions: which level answered, how sure it was, and what a person said."
  use Phoenix.LiveView
  import CascodeWeb.Components
  alias CascodeWeb.Feed

  @impl true
  def mount(params, session, socket) do
    case Feed.join(socket, params, session) do
      {:none, path} -> {:ok, redirect(socket, to: path)}
      socket -> {:ok, assign(socket, page_title: socket.assigns.title)}
    end
  end

  @impl true
  def handle_info(msg, socket), do: Feed.info(msg, socket)

  @impl true
  def handle_event("rate", params, socket), do: Feed.rate(socket, params)

  @impl true
  def render(assigns) do
    ~H"""
    <div class="cascode">
      <.header
        base={@base}
        chat={@chat}
        environment={@environment}
        environments={@environments}
        current={:decisions}
        up={@up}
        title={@title}
      />
      <div class="page">
        <p :if={@turns == []} class="hint">Nothing has been said yet.</p>
        <div :if={@turns != []} class="scroll">
          <table>
            <thead>
              <tr>
                <th>Said</th>
                <th>Level</th>
                <th>Confidence</th>
                <th>Model</th>
                <th>Time</th>
                <th>Tokens</th>
                <th>State</th>
                <th>Rating</th>
              </tr>
            </thead>
            <tbody>
              <tr :for={t <- Enum.reverse(@turns)} id={"decision-#{t.id}"}>
                <td>
                  <.link :if={t.run} navigate={@base <> "/runs/#{t.run}"}>{cut(t.text)}</.link>{if !t.run, do: cut(t.text)}
                </td>
                <td>{level(t.tier)}</td>
                <td>{confidence(t.confidence)}</td>
                <td>{t.took["model"]}</td>
                <td>{seconds(t.took["ms"])}</td>
                <td>{t.took["tokens"]}</td>
                <td>{t.state}</td>
                <td>
                  <.rating :if={t.decision} turn={t} />
                </td>
              </tr>
            </tbody>
          </table>
        </div>
      </div>
    </div>
    """
  end

  defp cut(text), do: if(String.length(text) > 60, do: String.slice(text, 0, 60) <> "…", else: text)
  defp confidence(c) when is_number(c), do: "#{round(c * 100)}%"
  defp confidence(_), do: "none given"
end
