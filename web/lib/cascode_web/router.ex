defmodule CascodeWeb.Router do
  @moduledoc """
  `cascode_session/2` mounts the pages of a session in a Phoenix router, inside a scope that signs people in:

      import CascodeWeb.Router

      scope "/" do
        pipe_through [:browser, :require_user]
        cascode_session "/assistant", session: MySession, title: "Helper"
      end

  The pages are the chat at the path, `path/decisions` and `path/runs/:run`, and `path/assets` holds their script and
  style. They need the endpoint to have `socket "/live", Phoenix.LiveView.Socket`, as any LiveView page does. They use no
  inline script or style, so a strict content security policy fits.

  `cascode_environments/2` mounts the pages of several environments (`Cascode.Environment`) in the same way:

      cascode_environments "/environments", environments: ["assistant", "watch"]

  They are the list at the path, and for each environment `path/NAME` (what it senses, does and forgets, its events, and a
  form to try one), `path/NAME/design` (each rule and each step of its skills, to change with a model's help), `path/NAME/chat` for one with a person in it, `path/NAME/decisions` and `path/NAME/runs/:run`.
  `:environments` holds names, or `{name, session}` for one whose session has another name. Whoever may open these pages may
  send events and change the settings, and what an environment may do when it was started with `design: true`.

  Options: `:session` (required; a name that can be written out in the router, such as an atom or `{:via, Registry,
  {Reg, name}}`; the process may start later), `:title`, `:socket` (the path of the socket, "/live") and `:on_mount`
  (as `live_session/3` takes it, to check who is looking).
  """

  defmacro cascode_session(path, opts) do
    quote bind_quoted: [path: path, opts: opts] do
      import Phoenix.LiveView.Router

      server = Cascode.Options.fetch!(opts, :session)
      title = Keyword.get(opts, :title, "Assistant")
      base = __MODULE__ |> Phoenix.Router.scoped_path(path) |> String.trim_trailing("/")
      private = %{cascode: %{base: base, socket: Keyword.get(opts, :socket, "/live")}}
      mount = if opts[:on_mount], do: [on_mount: opts[:on_mount]], else: []

      scope path, alias: false do
        forward "/assets", CascodeWeb.Assets

        live_session :"cascode_#{base}",
                     [
                       session: {CascodeWeb.Router, :session, [server, base, title]},
                       root_layout: {CascodeWeb.Layouts, :root}
                     ] ++
                       mount do
          live "/", CascodeWeb.ChatLive, :chat, private: private
          live "/decisions", CascodeWeb.DecisionsLive, :decisions, private: private
          live "/runs/:run", CascodeWeb.RunLive, :run, private: private
        end
      end
    end
  end

  defmacro cascode_environments(path, opts) do
    quote bind_quoted: [path: path, opts: opts] do
      import Phoenix.LiveView.Router

      environments = Cascode.Options.fetch!(opts, :environments)
      title = Keyword.get(opts, :title, "Environments")
      base = __MODULE__ |> Phoenix.Router.scoped_path(path) |> String.trim_trailing("/")
      private = %{cascode: %{base: base, socket: Keyword.get(opts, :socket, "/live")}}
      mount = if opts[:on_mount], do: [on_mount: opts[:on_mount]], else: []

      scope path, alias: false do
        forward "/assets", CascodeWeb.Assets, [], as: :cascode_environments_assets

        live_session :"cascode_environments_#{base}",
                     [
                       session: {CascodeWeb.Router, :several, [environments, base, title]},
                       root_layout: {CascodeWeb.Layouts, :root}
                     ] ++
                       mount do
          live "/", CascodeWeb.EnvironmentsLive, :environments, private: private
          live "/:env", CascodeWeb.EnvironmentLive, :environment, private: private
          live "/:env/design", CascodeWeb.DesignLive, :design, private: private
          live "/:env/chat", CascodeWeb.ChatLive, :chat, private: private
          live "/:env/decisions", CascodeWeb.DecisionsLive, :decisions, private: private
          live "/:env/runs/:run", CascodeWeb.RunLive, :run, private: private
        end
      end
    end
  end

  @doc false
  def several(_conn, environments, base, title),
    do: %{"cascode" => %{"environments" => environments |> value() |> environments(), "base" => base, "title" => title}}

  @doc false
  def environments(all) do
    for one <- all do
      case one do
        {name, server} -> {name, server}
        name when is_binary(name) -> {name, Cascode.Environment.session(name)}
      end
    end
  end

  @doc false
  # `{:env, app, key}` is a value that is set when the application runs, not when its router is compiled
  def session(_conn, server, base, title),
    do: %{"cascode" => %{"server" => value(server), "base" => base, "title" => value(title)}}

  defp value({:env, app, key}), do: Application.fetch_env!(app, key)
  defp value(other), do: other
end
