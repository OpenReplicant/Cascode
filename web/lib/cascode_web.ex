defmodule CascodeWeb do
  @moduledoc """
  Pages for a `Cascode.Session`, to mount in a Phoenix router (`CascodeWeb.Router.cascode_session/2`) or to run alone:

      {CascodeWeb, session: MySession, password: fn -> System.fetch_env!("PAGE_PASSWORD") end}

  or the pages of several environments (`Cascode.Environment`), each with its sources, its levels and its events:

      {CascodeWeb, environments: ["assistant", "watch"], password: fn -> System.fetch_env!("PAGE_PASSWORD") end}

  Options:

  - `:session`, the session's name, as `GenServer.start_link/3` takes it. The session may start later, and
    be restarted; the pages say "not answering" meanwhile. Its chat is the first page;
  - `:environments`, the names of environments, or `{name, session}` for one whose session has another name. They are at
    `/environments`, which is the first page when there is no `:session`. One of the two is required, and both may be given:
    when the session is one of the environments, the first page is its chat there;
  - `:password` (required), at least 12 bytes, or a function of no arguments that returns it, which is called here, so
    that no child specification or supervisor report holds it. Any name signs in with it;
  - `:today`, which makes the list of the environments the page Today and the first page: `[{name, list}]`, what else may wait for the person's yes, each
    a function of no arguments that gives `{:ok, [%{text: ..., url: ..., at: ...}]}` (`url` and `at`, a time in ISO 8601, may be left out; with `wrong: true` it is something that went wrong, not something that waits) or anything else when
    it cannot say. It is called every 30 s while the page is open, and has 10 s. `[]` when there is nothing but the environments. The yes itself is given
    at the `url`, not here;
  - `:port` (8110), `:bind` (`{127, 0, 0, 1}`) and `:title` ("Assistant").

  One of these runs per node. It needs no configuration from the host.
  """
  use Supervisor

  @doc """
  What `CascodeWeb.ChatLive` gets as its session when another page draws it inside itself:

      live_render(@socket, CascodeWeb.ChatLive, id: "chat", session: CascodeWeb.beside(MySession))

  That page serves `CascodeWeb.Assets` (`app.css`, which touches only what is inside, and `hooks.js`, which puts the hooks in `window.liveHooks`,
  for its `LiveSocket`), and lets in only who may read the conversation and speak in it. Options: `:title`, and `:base`, where
  the decisions and runs are (a path, or an address such as `http://127.0.0.1:8110`); without it there are no links to them.
  """
  def beside(session, opts \\ []),
    do: %{"cascode" => %{"server" => session, "base" => opts[:base], "title" => opts[:title] || "Assistant"}}

  def start_link(opts), do: Supervisor.start_link(__MODULE__, opts)

  @impl true
  def init(opts) do
    environments = CascodeWeb.Router.environments(opts[:environments] || [])
    session = opts[:session]
    session || environments != [] || raise ArgumentError, "CascodeWeb needs a :session or :environments"
    password = secret(opts[:password])
    Application.put_env(:cascode_web, :session, session)
    Application.put_env(:cascode_web, :environments, environments)
    Application.put_env(:cascode_web, :today, today(opts[:today], environments))
    Application.put_env(:cascode_web, :title, opts[:title] || "Assistant")
    # a host that has set these keeps its own
    if Application.get_env(:phoenix, :json_library) == nil, do: Application.put_env(:phoenix, :json_library, JSON)

    if Application.get_env(:phoenix, :filter_parameters) == nil,
      do:
        Application.put_env(
          :phoenix,
          :filter_parameters,
          Phoenix.Logger.compile_filter(["text", "note", "password", "field"])
        )

    Application.put_env(:cascode_web, :password, password)
    # the endpoint's own settings are its start options; Phoenix wants the key to exist
    if Application.get_env(:cascode_web, CascodeWeb.Endpoint) == nil,
      do: Application.put_env(:cascode_web, CascodeWeb.Endpoint, [])

    endpoint = [
      adapter: Bandit.PhoenixAdapter,
      pubsub_server: CascodeWeb.PubSub,
      render_errors: [formats: [html: CascodeWeb.Standalone.ErrorHTML], layout: false],
      # a page may open the socket only to the address it came from, through a proxy too (it passes the Host on)
      check_origin: :conn,
      server: true,
      http: [ip: opts[:bind] || {127, 0, 0, 1}, port: opts[:port] || 8110],
      # new at each start: a browser that was signed in signs in again by itself
      secret_key_base: Base.encode64(:crypto.strong_rand_bytes(48)),
      live_view: [signing_salt: Base.encode64(:crypto.strong_rand_bytes(12))]
    ]

    Supervisor.init([{Phoenix.PubSub, name: CascodeWeb.PubSub}, {CascodeWeb.Endpoint, endpoint}],
      strategy: :one_for_one
    )
  end

  defp today(nil, _), do: nil
  defp today(_, []), do: raise(ArgumentError, ":today needs :environments")

  defp today(lists, _) do
    Enum.all?(lists, &match?({name, f} when is_binary(name) and is_function(f, 0), &1)) ||
      raise ArgumentError, ":today is a list of {name, function of no arguments}"

    lists
  end

  defp secret(fun) when is_function(fun, 0), do: secret(fun.())
  defp secret(password) when is_binary(password) and byte_size(password) >= 12, do: password
  defp secret(_), do: raise(ArgumentError, "the password is missing or shorter than 12 bytes")
end
