defmodule CascodeWeb.Assets do
  @moduledoc """
  The page's script and style, and the libraries as their packages ship them: no build step. Phoenix's two come from their packages;
  G6 5.1.1 (`@antv/g6`, `dist/g6.min.js`, MIT), which draws the maps, is in `priv/static/g6` with its licence.
  """
  use Plug.Builder

  # Plug's forgery check, which a host's pages go through, would refuse to send a script to a page's own `<script>`
  plug :public
  plug Plug.Static, at: "/", from: {:phoenix, "priv/static"}, only: ["phoenix.min.js"]
  plug Plug.Static, at: "/", from: {:phoenix_live_view, "priv/static"}, only: ["phoenix_live_view.min.js"]
  plug Plug.Static, at: "/", from: :cascode_web, only: ["app.js", "hooks.js", "map.js", "app.css", "g6"]
  plug :missing

  defp public(conn, _), do: put_private(conn, :plug_skip_csrf_protection, true)
  defp missing(conn, _), do: conn |> send_resp(404, "not found") |> halt()
end
