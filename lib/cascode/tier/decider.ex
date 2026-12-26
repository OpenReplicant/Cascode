defmodule Cascode.Tier.Decider do
  @moduledoc """
  A level that the program gives: a function that is asked about each input, such as a model that was trained for this one
  decision, or something that keeps up with a fast world by itself.

      {Cascode.Tier.Decider, name: "pilot", run: fn input -> {:ok, "left"} end}

  `run` returns `{:ok, action}`, `{:ok, action, confidence}`, or `:abstain`. One that fails or returns anything else abstains, with
  the reason in the ledger: a level after it, or nobody, then answers.
  """
  @behaviour Cascode.Tier

  @impl true
  def init(opts, _taught), do: {:ok, Map.new(Keyword.take(opts, [:name, :run]))}

  @impl true
  def decide(input, %{name: name, run: run}) do
    case run.(input) do
      {:ok, action} when is_binary(action) -> {:answer, action, nil, %{"decider" => name}}
      {:ok, action, c} when is_binary(action) and is_number(c) -> {:answer, action, c, %{"decider" => name}}
      :abstain -> :abstain
      _ -> {:abstain, %{"decider" => name, "reason" => "it returned no action"}}
    end
  rescue
    e -> {:abstain, %{"decider" => name, "reason" => "it failed: #{inspect(e.__struct__)}"}}
  catch
    :exit, _ -> {:abstain, %{"decider" => name, "reason" => "it did not answer"}}
  end
end
