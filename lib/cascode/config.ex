defmodule Cascode.Config do
  @moduledoc "An instance's settings, checked once at start and kept where `Cascode.decide/2` can read them."

  @enforce_keys [:name, :ledger_path]
  defstruct [
    :name,
    :ledger_path,
    tiers: [
      {Cascode.Tier.ExactCache, []},
      {Cascode.Tier.RuleMatch, rules: []},
      {Cascode.Tier.NearestCase, []},
      {Cascode.Tier.Skills, []}
    ],
    system2: {Cascode.System2.Unconfigured, []},
    system2_timeout_ms: 60_000,
    context_manager: Cascode.System2.ContextManager.Passthrough,
    tools: nil,
    catalog: [],
    notify: nil,
    # OTP's default: more restarts than this in the window stops the instance and escalates to its parent
    restart_intensity: {3, 5}
  ]

  @type t :: %__MODULE__{}

  @spec new(keyword) :: t
  def new(opts) do
    opts = Keyword.put_new(opts, :name, Cascode)
    config = struct!(__MODULE__, opts)
    config = %{config | tools: config.tools || Cascode.System2.Tools.starter()}

    for {module, _} <- config.tiers do
      Code.ensure_loaded!(module)
      function_exported?(module, :decide, 2) || raise ArgumentError, "#{inspect(module)} is not a Cascode.Tier"
    end

    config
  end

  def put(%__MODULE__{name: name} = config), do: :persistent_term.put({__MODULE__, name}, config)

  def get(name) do
    :persistent_term.get({__MODULE__, name})
  rescue
    ArgumentError -> raise ArgumentError, "no Cascode instance named #{inspect(name)} has started"
  end
end
