defmodule Cascode do
  @moduledoc """
  The cascade: ask the System 1 tiers in order, and System 2 when they all abstain; write every decision to the
  ledger.

  A decision entry is `%{"kind" => "decision", "situation" => s, "tier" => t, "action" => a, "confidence" => c}`,
  with `"tier" => "system2"` when System 2 answered and `"kind" => "no_decision"` when it could not. Nothing about
  reward, labels or expected answers goes in: a situation is what the caller saw.
  """

  @doc "Decides a situation (a JSON-shaped map with string keys)."
  @spec decide(map) :: {:ok, %{String.t() => term}} | {:error, term}
  def decide(situation) when is_map(situation) do
    case first_answer(Cascode.Tiers.order(), situation) do
      {tier, action, confidence} ->
        record(situation, tier_name(tier), action, confidence)

      nil ->
        case Cascode.System2.run(situation) do
          {:ok, %{"action" => action} = reply} ->
            for tier <- Cascode.Tiers.order(), function_exported?(tier, :learn, 3) do
              safely(fn -> tier.learn(situation, action, "system2") end, :ok)
            end

            record(situation, "system2", action, reply["confidence"])

          {:error, reason} ->
            {:ok, _} =
              Cascode.Ledger.append(%{"kind" => "no_decision", "situation" => situation, "reason" => inspect(reason)})

            {:error, reason}
        end
    end
  end

  defp first_answer([], _situation), do: nil

  defp first_answer([tier | rest], situation) do
    case safely(fn -> tier.decide(situation) end, :abstain) do
      {:answer, action, confidence} -> {tier, action, confidence}
      :abstain -> first_answer(rest, situation)
    end
  end

  defp record(situation, tier, action, confidence) do
    entry = %{
      "kind" => "decision",
      "situation" => situation,
      "tier" => tier,
      "action" => action,
      "confidence" => confidence
    }

    {:ok, seq} = Cascode.Ledger.append(entry)
    Cascode.Observe.emit(%{"kind" => "decision", "tier" => tier, "seq" => seq})
    {:ok, Map.put(entry, "seq", seq)}
  end

  # a tier that is down (restarting) or crashes counts as abstaining, so one tier's restart never stops decisions
  defp safely(f, fallback) do
    f.()
  catch
    :exit, _ -> fallback
  end

  @doc false
  def tier_name(tier), do: tier |> Module.split() |> List.last() |> Macro.underscore()
end
