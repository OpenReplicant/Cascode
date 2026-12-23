defmodule CascodeWeb.Components do
  @moduledoc "What the pages are made of: the navigation, the tree of steps, a rating, and a reply as it is shown."
  use Phoenix.Component

  attr :base, :string, required: true
  attr :current, :atom, required: true
  attr :up, :any, required: true, doc: "whether the session answers; nil while the page connects"
  attr :title, :string, required: true
  attr :inside, :boolean, default: false, doc: "whether it is in another page, which says what this is"
  slot :inner_block

  def header(assigns) do
    ~H"""
    <header>
      <h1 :if={!@inside}>{@title}</h1>
      <nav :if={!@inside} aria-label="Pages">
        <.link navigate={@base <> "/"} aria-current={@current == :chat && "page"}>Chat</.link>
        <.link navigate={@base <> "/decisions"} aria-current={@current == :decisions && "page"}>Decisions</.link>
      </nav>
      <span class={["up", @up && "on"]} role="status">{status(@up)}</span>
      {render_slot(@inner_block)}
      <.to :if={@inside && @base} path={@base <> "/decisions"} inside>Decisions</.to>
    </header>
    """
  end

  attr :path, :string, required: true
  attr :inside, :boolean, default: false
  slot :inner_block, required: true

  @doc "A link to another of these pages: a new window when this one is inside another page."
  def to(assigns) do
    ~H"""
    <.link :if={!@inside} navigate={@path}>{render_slot(@inner_block)}</.link>
    <a :if={@inside} href={@path} target="_blank" rel="noreferrer">{render_slot(@inner_block)}</a>
    """
  end

  defp status(nil), do: "connecting"
  defp status(up), do: if(up, do: "connected", else: "not answering")

  attr :turn, :map, required: true

  def rating(assigns) do
    ~H"""
    <button
      type="button"
      aria-pressed={to_string(@turn.rating == "good")}
      phx-click="rate"
      phx-value-turn={@turn.id}
      phx-value-good="true"
    >
      Good
    </button>
    <button
      type="button"
      aria-pressed={to_string(@turn.rating == "bad")}
      phx-click="rate"
      phx-value-turn={@turn.id}
      phx-value-good="false"
    >
      Bad
    </button>
    """
  end

  attr :steps, :list, required: true, doc: "all the steps of a turn"
  attr :items, :list, default: nil, doc: "those to show; the ones of no sub-agent when not given"
  attr :results, :boolean, default: true
  attr :detail, :boolean, default: false, doc: "with the share of the time, and a button for the whole entry"
  attr :total, :integer, default: 1
  attr :entries, :map, default: %{}, doc: "the entries that were asked for, by step id, as text"

  def steps(assigns) do
    items = assigns.items || roots(assigns.steps)
    assigns = assign(assigns, :items, items)

    ~H"""
    <ol class={["steps", @detail && "tree"]}>
      <li :for={s <- @items} class={s.state}>
        <span :if={@detail and to_string(s.kind) != s.name} class="kind">{s.kind}</span>
        <span class="what">{s.name}</span>
        <code :if={s.with}>{s.with}</code>
        <span :if={@detail} class="meta">{s.state}{meta(s)}</span>
        <button :if={@detail} type="button" phx-click="entry" phx-value-seq={s.id}>
          {if @entries[s.id], do: "Hide entry", else: "Whole entry"}
        </button>
        <progress :if={@detail and is_integer(s.ms)} value={s.ms} max={@total} aria-label="share of the time">{s.ms}</progress>
        <pre :if={@entries[s.id]} class="entry">{@entries[s.id]}</pre>
        <pre :if={s.out not in [nil, ""] and (@results or s.state == :failed)}>{s.out}</pre>
        <.steps
          :if={s.kind == :agent and s.child}
          steps={@steps}
          items={Enum.filter(@steps, &(&1.run == s.child))}
          results={@results}
          detail={@detail}
          total={@total}
          entries={@entries}
        />
      </li>
    </ol>
    """
  end

  defp roots(steps) do
    children = for %{kind: :agent, child: child} <- steps, child, do: child
    Enum.reject(steps, &(&1.run in children))
  end

  defp meta(s) do
    [s.ms && " · #{seconds(s.ms)}", s.tokens && " · #{s.tokens} tokens"] |> Enum.filter(& &1) |> Enum.join()
  end

  def seconds(ms) when is_integer(ms), do: "#{Float.round(ms / 1000, 1)} s"
  def seconds(_), do: ""

  @doc "A ledger entry as indented, escaped JSON."
  def pretty(term, pad \\ "")
  def pretty(nil, _), do: "(no such entry)"

  def pretty(map, pad) when is_map(map) and map_size(map) > 0 do
    inner = pad <> "  "
    pairs = for {k, v} <- Enum.sort(map), do: inner <> JSON.encode!(to_string(k)) <> ": " <> pretty(v, inner)
    "{\n" <> Enum.join(pairs, ",\n") <> "\n" <> pad <> "}"
  end

  def pretty([_ | _] = list, pad) do
    inner = pad <> "  "
    "[\n" <> Enum.map_join(list, ",\n", &(inner <> pretty(&1, inner))) <> "\n" <> pad <> "]"
  end

  def pretty(other, _), do: JSON.encode!(other)

  attr :text, :string, required: true

  @doc "A reply: paragraphs, blocks of code, and code and bold in a line. The rest stays as it was written."
  def said(assigns) do
    ~H"""
    <%= for {kind, part} <- blocks(@text) do %>
      <pre :if={kind == :code}><code>{part}</code></pre>
      <p :if={kind == :text}>{line(part)}</p>
    <% end %>
    """
  end

  # not a template: a space in one would show
  defp line(text) do
    for {kind, part} <- in_line(text) do
      {:safe, part} = Phoenix.HTML.html_escape(part)

      case kind do
        :text -> {:safe, part}
        :code -> {:safe, ["<code>", part, "</code>"]}
        :bold -> {:safe, ["<strong>", part, "</strong>"]}
      end
    end
  end

  @doc "The blocks of a text: `{:text, paragraph}` and `{:code, lines}`. A block of code that was never closed is one."
  def blocks(text) do
    text
    |> String.split(~r/^[ \t]*```[^\n]*\n?/m)
    |> Enum.with_index()
    |> Enum.flat_map(fn
      {code, i} when rem(i, 2) == 1 -> [{:code, String.trim_trailing(code, "\n")}]
      {text, _} -> for p <- String.split(text, ~r/\n\s*\n/), p = String.trim(p), p != "", do: {:text, p}
    end)
  end

  @doc "The parts of a line."
  def in_line(text) do
    for part <- Regex.split(~r/`[^`\n]+`|\*\*[^*\n]+\*\*/, text, include_captures: true), part != "" do
      case part do
        "`" <> _ when byte_size(part) > 2 -> {:code, String.trim(part, "`")}
        "**" <> _ when byte_size(part) > 4 -> {:bold, String.trim(part, "*")}
        _ -> {:text, part}
      end
    end
  end
end
