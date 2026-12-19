defmodule Cascode.Cell do
  @moduledoc """
  The cell behaviour: a part of the system that Cascode runs, watches and restarts alone. Cascode runs cells and
  responds to what they report; what cells a system should have, and approving a change to one, are Morphogen's.

  A cell module declares its spec (what it is for and how it is measured) and handles requests; Cascode runs it in
  `Cascode.Cell.Server` under the placement backend, so the module holds no process code of its own:

      defmodule Triage do
        @behaviour Cascode.Cell
        def spec, do: %{intent: "route a message to a task class", kpis: %{"error" => "no worse than System 2"}}
        def init(_arg), do: {:ok, %{}}
        def handle_request(msg, state), do: {:reply, Cascode.decide(%{"message" => msg}), state}
      end

      Cascode.Cell.start("triage", Triage, [])
      Cascode.Cell.request("triage", "fix the build")

  A cell in another language is an OS process behind a port; a component off the BEAM that Cascode does not run is
  a proxy (`Cascode.Proxy`). Each request is reported to `Cascode.Observe`.
  """

  @typedoc """
  What a cell is for. Required: `:intent` (a paragraph) and `:kpis` (name => target). Optional: `:inputs`,
  `:outputs` (schemas), `:privacy` (`:local_only` or `:any_provider`, default `:local_only`) and `:risk`
  (`:low`, `:medium` or `:high`, default `:high`). The defaults are the strict ends.
  """
  @type spec :: %{
          required(:intent) => String.t(),
          required(:kpis) => map,
          optional(:inputs) => map,
          optional(:outputs) => map,
          optional(:privacy) => :local_only | :any_provider,
          optional(:risk) => :low | :medium | :high
        }

  @callback spec() :: spec
  @callback init(arg :: term) :: {:ok, state :: term} | {:stop, reason :: term}
  @callback handle_request(request :: term, state :: term) ::
              {:reply, reply :: term, state :: term} | {:stop, reason :: term, reply :: term, state :: term}
  @callback handle_info(msg :: term, state :: term) :: {:noreply, state :: term}
  @optional_callbacks handle_info: 2

  @doc "Starts `module` as the cell `name` through the placement function."
  def start(name, module, arg \\ []), do: Cascode.Placement.start(name, Cascode.Cell.Server, {name, module, arg})

  @doc "Sends a request to the cell `name` and waits for its reply."
  def request(name, request, timeout \\ 5_000),
    do: GenServer.call(Cascode.Placement.via(name), {:request, request}, timeout)

  @doc "The spec of the cell `name`, with the defaults filled in."
  def spec(name), do: GenServer.call(Cascode.Placement.via(name), :spec)

  @doc "Checks a spec and fills in the strict defaults."
  @spec check_spec(map) :: {:ok, spec} | {:error, term}
  def check_spec(%{intent: intent, kpis: kpis} = spec) when is_binary(intent) and is_map(kpis) do
    spec = Map.merge(%{privacy: :local_only, risk: :high, inputs: %{}, outputs: %{}}, spec)

    cond do
      spec.privacy not in [:local_only, :any_provider] -> {:error, {:bad_privacy, spec.privacy}}
      spec.risk not in [:low, :medium, :high] -> {:error, {:bad_risk, spec.risk}}
      true -> {:ok, spec}
    end
  end

  def check_spec(spec), do: {:error, {:spec_needs_intent_and_kpis, spec}}
end
