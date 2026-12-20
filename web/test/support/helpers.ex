defmodule CascodeWeb.Test.Says do
  @moduledoc "A tier that does what it is told: the function gets the input and returns what `decide/2` may."
  @behaviour Cascode.Tier
  def init(opts, _taught), do: {:ok, opts[:does]}
  def decide(input, does), do: does.(input)
end

defmodule CascodeWeb.Test.Steps do
  @moduledoc "A tier that appends a run with a tool, a sub-agent and its own tool to the ledger, as System 2 does."
  @behaviour Cascode.Tier
  alias Cascode.Ledger

  def init(_opts, _taught), do: {:ok, nil}

  def decide(_input, _state, ledger) do
    {:ok, run, ledger} = Ledger.append(ledger, %{"kind" => "run", "task" => "t", "model" => "m"})

    ledger =
      put(ledger, %{"kind" => "step", "step" => "model", "run" => run, "text" => "hm", "usage" => %{"total" => 10}})

    tool = %{"kind" => "step", "step" => "tool", "tool" => "read", "ok" => true, "result" => "<b>a</b>"}
    ledger = put(ledger, Map.merge(tool, %{"run" => run, "arguments" => %{"path" => "a.txt"}}))

    {:ok, child, ledger} =
      Ledger.append(ledger, %{"kind" => "run", "parent" => run, "agent" => "researcher", "task" => "look"})

    ledger = put(ledger, Map.merge(tool, %{"run" => child, "tool" => "search", "arguments" => %{"q" => "x"}}))
    ledger = put(ledger, %{"kind" => "run_end", "run" => child, "reason" => "done", "ms" => 5, "tokens" => 3})
    ledger = put(ledger, %{"kind" => "run_end", "run" => run, "reason" => "done", "ms" => 20, "tokens" => 13})
    {{:answer, "done", 0.9, %{"model" => "m", "ms" => 20, "tokens" => 13}}, ledger}
  end

  defp put(ledger, entry) do
    {:ok, _, ledger} = Ledger.append(ledger, entry)
    ledger
  end
end

defmodule CascodeWeb.Test.HostRouter do
  use Phoenix.Router
  import CascodeWeb.Router

  pipeline :browser do
    plug :fetch_session
    plug :protect_from_forgery
  end

  scope "/team" do
    pipe_through :browser

    scope "/" do
      cascode_session("/helper", session: :host_session, title: "Helper")
    end
  end
end

defmodule CascodeWeb.Test.HostEndpoint do
  use Phoenix.Endpoint, otp_app: :cascode_web
  socket "/live", Phoenix.LiveView.Socket, websocket: false, longpoll: false
  plug Plug.Session, store: :cookie, key: "_host", signing_salt: "host"
  plug CascodeWeb.Test.HostRouter
end
