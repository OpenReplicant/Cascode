defmodule CascodeWeb.Assets do
  @moduledoc "The page's script and style, and the two libraries as their packages ship them: no build step."
  use Plug.Builder

  plug Plug.Static, at: "/", from: {:phoenix, "priv/static"}, only: ["phoenix.min.js"]
  plug Plug.Static, at: "/", from: {:phoenix_live_view, "priv/static"}, only: ["phoenix_live_view.min.js"]
  plug Plug.Static, at: "/", from: :cascode_web, only: ["app.js", "app.css"]
  plug :missing

  defp missing(conn, _), do: conn |> send_resp(404, "not found") |> halt()
end
