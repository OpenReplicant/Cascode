defmodule CascodeWeb.Endpoint do
  @moduledoc "The endpoint of `CascodeWeb`, configured when it starts."
  use Phoenix.Endpoint, otp_app: :cascode_web

  @session [store: :cookie, key: "_cascode_web", signing_salt: "session", same_site: "Strict"]

  socket "/live", Phoenix.LiveView.Socket, websocket: [connect_info: [session: @session]], longpoll: false

  plug Plug.Parsers, parsers: [:urlencoded], pass: ["*/*"]
  plug Plug.Session, @session
  plug CascodeWeb.Standalone
end
