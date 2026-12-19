defmodule Cascode do
  @moduledoc """
  Cascode is the cascading agent loop, as a library any Elixir process can embed.

  An input goes down the System 1 tiers in order (exact cache, rule match, nearest case, compiled skills); each
  answers with an action and a confidence, or abstains. When every tier abstains, the input goes to the System 2
  tier: an LLM agent behind one wrapper (`Cascode.System2`). Every decision is appended to the ledger, and each
  System 2 answer is also recorded as a candidate for a new System 1 skill.

  Start an instance in your own supervision tree:

      children = [{Cascode, name: MyApp.Cascode, ledger_path: "var/ledger.jsonl"}]

      {:ok, decision} = Cascode.decide(MyApp.Cascode, %{"text" => "refund order 7"})
      decision["tier"]  # "exact_cache", "rule_match", ..., or "system2"

  Options (`Cascode.Config`): `:name` (default `Cascode`), `:ledger_path` (required), `:tiers`
  (`[{module, opts}]`, in order), `:system2` (`{backend, opts}`), `:system2_timeout_ms`, `:context_manager`,
  `:tools` (System 2's advertised set), `:catalog` (what `find_tools` searches), `:notify` (a function given
  every decision, for whoever watches the loop) and `:restart_intensity`.

  What the loop is for, which cells exist and whether a change is approved are not Cascode's: an implementation on
  it (Morphogen) decides those.
  """
  use Supervisor

  alias Cascode.{Config, Ledger, Tier, System2}

  def start_link(opts) do
    config = Config.new(opts)
    Supervisor.start_link(__MODULE__, config, name: config.name)
  end

  def child_spec(opts) do
    %{id: Keyword.get(opts, :name, __MODULE__), start: {__MODULE__, :start_link, [opts]}, type: :supervisor}
  end

  @impl true
  def init(config) do
    Config.put(config)
    {max_restarts, max_seconds} = config.restart_intensity

    tiers =
      for {module, opts} <- config.tiers do
        Supervisor.child_spec({Tier.Server, {config.name, module, opts}}, id: Tier.server_name(config.name, module))
      end

    children = [{Ledger, config}] ++ tiers ++ [{System2, config}]
    Supervisor.init(children, strategy: :one_for_one, max_restarts: max_restarts, max_seconds: max_seconds)
  end

  @doc """
  Decides an input (a JSON-shaped map with string keys). Returns `{:ok, decision}`, where the decision is the
  ledger entry plus its `"seq"`, or `{:error, reason}` when System 2 could not answer (that is recorded too).

  It runs in the caller. A tier that is down (restarting) or crashes counts as abstaining, so one tier's restart
  never stops decisions.
  """
  @spec decide(atom, map) :: {:ok, map} | {:error, term}
  def decide(instance \\ __MODULE__, input) when is_map(input) do
    config = Config.get(instance)

    case first_answer(config, input) do
      {tier, action, confidence} ->
        record(config, %{"input" => input, "tier" => tier, "action" => action, "confidence" => confidence})

      nil ->
        system2(config, input)
    end
  end

  defp first_answer(config, input) do
    Enum.find_value(config.tiers, fn {module, _} ->
      case safely(fn -> Tier.Server.decide(config.name, module, input) end, :abstain) do
        {:answer, action, confidence} -> {Tier.name(module), action, confidence}
        :abstain -> nil
      end
    end)
  end

  defp system2(config, input) do
    case System2.run(config.name, input) do
      {:ok, %{"action" => action} = reply} ->
        for {module, _} <- config.tiers do
          safely(fn -> Tier.Server.learn(config.name, module, input, action, "system2") end, :ok)
        end

        {:ok, decision} =
          record(config, %{
            "input" => input,
            "tier" => "system2",
            "action" => action,
            "confidence" => reply["confidence"]
          })

        # what System 2 did here is a candidate for a new System 1 skill; growing one from it is not the loop's job
        {:ok, _} =
          Ledger.append(config.name, %{
            "kind" => "skill_candidate",
            "decision" => decision["seq"],
            "input" => input,
            "action" => action,
            "steps" => Map.get(reply, "steps", [])
          })

        {:ok, decision}

      {:error, reason} ->
        entry = %{"kind" => "no_decision", "input" => input, "reason" => inspect(reason)}
        {:ok, seq} = Ledger.append(config.name, entry)
        notify(config, Map.put(entry, "seq", seq))
        {:error, reason}
    end
  end

  defp record(config, fields) do
    entry = Map.put(fields, "kind", "decision")
    {:ok, seq} = Ledger.append(config.name, entry)
    decision = Map.put(entry, "seq", seq)
    notify(config, decision)
    {:ok, decision}
  end

  defp notify(%{notify: nil}, _), do: :ok
  defp notify(%{notify: f}, event), do: safely(fn -> f.(event) end, :ok)

  defp safely(f, fallback) do
    f.()
  catch
    :exit, _ -> fallback
    :error, _ -> fallback
  end
end
