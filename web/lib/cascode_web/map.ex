defmodule CascodeWeb.Map do
  @moduledoc """
  A map: the parts of something as boxes in groups, with the links between them. A box can be picked, and what is at work lights up.

      <CascodeWeb.Map.map id="map" data={@map} selected={@part} pick="part" assets={@base <> "/assets"} label="..." />

  `data` is a map:

  - `groups`, each `%{id, title, column}`: those of one column stand one under another;
  - `parts`, each `%{id, group, title}` and any of `about` (a few words under the title), `count`, `strong` (a coloured edge), `off`, `loose` (a
    dashed edge) and `mark`, a coloured box: `"on"` or `"warn"`;
  - `links`, each `%{from, to}`, a part or a whole group, `loose` for a dashed one, and `lit` for one that is lit. Those of the part that is picked are lit, or with `of` (a
    list of ids) those that stand for a link of it;
  - `layout`: `"lanes"` (the default) puts the groups side by side, or one under another where it is narrow. `"layers"`, `"web"` and `"rings"`
    leave the groups out and put the parts in the order of their links, as a net, or in circles. With `"placed"` the page says where things are:
    `width` and `height`; `at` of each part, `[x, y, width, height]` from the top left; `holds` of a part that others are drawn in; `path` of
    each link, an SVG path of M, C, H and L, with `text`, a word on it, whose middle is at `text_at`, `[x, y]`; and `notes`, each `%{x, y, text}`.

  A click sends the event `pick` with the part's id as `"part"`, or `nil` for a click beside them. `live/3` lights parts for a moment. The page
  should have the same parts as buttons too (`parts/1`): a drawing is of no use to a keyboard or a screen reader.

  It is drawn by G6 in `priv/static/map.js`, which another page can also use without LiveView. No inline style or script, so a strict content
  security policy fits.
  """
  use Phoenix.Component

  attr :id, :string, required: true
  attr :data, :map, required: true
  attr :selected, :string, default: nil
  attr :pick, :string, required: true, doc: "the event that a click sends"
  attr :assets, :string, required: true, doc: "where `CascodeWeb.Assets` is"
  attr :label, :string, required: true, doc: "what it shows, in words"

  def map(assigns) do
    ~H"""
    <div
      id={@id}
      class="map"
      phx-hook="CascodeMap"
      phx-update="ignore"
      role="region"
      aria-label={@label}
      data-map={JSON.encode!(Map.put_new(@data, :layout, "lanes"))}
      data-selected={@selected}
      data-pick={@pick}
      data-assets={@assets}
    >
    </div>
    """
  end

  attr :data, :map, required: true
  attr :pick, :string, required: true

  @doc "The parts of a map as buttons, by group."
  def parts(assigns) do
    ~H"""
    <div class="parts">
      <section :for={g <- @data.groups}>
        <h3>{g.title}</h3>
        <button :for={p <- @data.parts} :if={p.group == g.id} type="button" phx-click={@pick} phx-value-part={p.id}>
          {p.title}{if p[:off], do: " (off)"}
        </button>
      </section>
    </div>
    """
  end

  @doc "Lights the parts `ids` of the map `id` on a page."
  def live(socket, _id, []), do: socket
  def live(socket, id, ids), do: Phoenix.LiveView.push_event(socket, "cascode-map", %{map: id, live: ids})
end
