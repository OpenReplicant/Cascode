defmodule CascodeWeb.Standalone do
  @moduledoc """
  The router of `CascodeWeb` run alone. Every page, the socket and the JSON API ask for the password, by HTTP's Basic
  scheme, so a proxy that has signed a person in can give it for them; the name does not matter. Only `/health` is open.
  """
  use Phoenix.Router
  import CascodeWeb.Router

  @csp Enum.join(
         [
           "default-src 'none'",
           "script-src 'self'",
           "style-src 'self'",
           "img-src 'self' data:",
           "connect-src 'self'",
           "form-action 'self'",
           "base-uri 'none'",
           "frame-ancestors 'self'"
         ],
         "; "
       )

  pipeline :page do
    plug :accepts, ["html"]
    plug :signed_in
    plug :fetch_session
    plug :protect_from_forgery
    plug :put_secure_browser_headers, %{"content-security-policy" => @csp, "cache-control" => "no-store"}
    plug :let_in
  end

  pipeline :api do
    plug :signed_in
  end

  get "/health", CascodeWeb.Standalone.Health, []

  scope "/api" do
    pipe_through :api
    forward "/", CascodeWeb.API
  end

  scope "/" do
    pipe_through :page

    cascode_session("/",
      session: {:env, :cascode_web, :session},
      title: {:env, :cascode_web, :title},
      on_mount: CascodeWeb.Standalone.SignedIn
    )
  end

  defp signed_in(conn, _) do
    with {_, given} <- Plug.BasicAuth.parse_basic_auth(conn),
         true <- Plug.Crypto.secure_compare(given, Application.fetch_env!(:cascode_web, :password)) do
      conn
    else
      _ -> conn |> Plug.BasicAuth.request_basic_auth(realm: "Cascode") |> halt()
    end
  end

  defp let_in(conn, _), do: put_session(conn, "signed_in", true)
end

defmodule CascodeWeb.Standalone.SignedIn do
  @moduledoc "Lets a socket in only for a page that was signed in."
  import Phoenix.LiveView, only: [redirect: 2]

  def on_mount(:default, _params, %{"signed_in" => true}, socket), do: {:cont, socket}
  def on_mount(:default, _params, _session, socket), do: {:halt, redirect(socket, to: "/")}
end

defmodule CascodeWeb.Standalone.Health do
  @moduledoc "200 while the session's process is alive, else 503."
  def init(opts), do: opts

  def call(conn, _) do
    alive = match?(pid when is_pid(pid), GenServer.whereis(Application.fetch_env!(:cascode_web, :session)))
    if alive, do: Plug.Conn.send_resp(conn, 200, "ok"), else: Plug.Conn.send_resp(conn, 503, "not answering")
  end
end

defmodule CascodeWeb.Standalone.ErrorHTML do
  @moduledoc false
  def render(template, _assigns), do: Phoenix.Controller.status_message_from_template(template)
end
