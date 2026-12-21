defmodule Cascode.Session.Outcome do
  @moduledoc """
  What a session can see for itself of how a decision came out, without a model: one outcome for each decision, written
  when it is made. Its `"source"` is `"session"`, which no other may use, and it holds facts, never a `"result"`: whether
  an answer was good is for a person, the environment or a judge to say, so it cannot stand in for their word, teach a
  level or make memory leave an answer out.

  - `"ended"`: `"answered"`, `"interrupted"`, `"capped"` (out of steps, tokens or time), `"failed"`, or `"abstained"`,
    when every level was asked and none answered or said why; and `"why"`, for the last four, in one line;
  - `"stopped_by"`, of one that was interrupted: `"request"` (`Cascode.Session.interrupt/1`), `"message"`, `"event"` or
    `"conversation"` (another one began); with `"again" => true` when it was put back, to be decided again;
  - `"waited_ms"`, from the event's arrival in the ledger to its decision, with the time it waited its turn, or for a
    session that was down (the time of the work alone is the decision's `by`);
  - `"tokens"`, what System 2 took, its sub-agents included;
  - `"agents"`, its sub-agents in the order they began: `"agent"`, `"run"`, `"ended"` (`"done"` in place of
    `"answered"`; `"cut off"` when its run never said), `"why"`, `"ms"`, `"tokens"`, and `"changed"`, the repositories
    that a coding agent gave a patch for. That it is done says only that it stopped by itself: whether its tests passed is
    in its report and its tools' output, as text, and is not read here.
  """

  @caps ["out of steps", "out of tokens", "out of time"]

  @doc "The outcome of `decision`. `about` holds `waited`, `stopped`, `again` and `agents` (see `hear/2`), as far as known."
  def of(decision, about) do
    by = decision["by"] || %{}

    {ended, why} =
      if decision["action"], do: {"answered", nil}, else: ended(by["reason"], {"abstained", "every tier abstained"})

    agents = for {_, a} <- Enum.sort(about[:agents] || %{}), do: Map.put_new(a, "ended", "cut off")

    more = %{
      "why" => why,
      "stopped_by" => if(ended == "interrupted", do: about[:stopped]),
      "again" => if(ended == "interrupted" and about[:again], do: true),
      "waited_ms" => about[:waited],
      "tokens" => by["tokens"],
      "agents" => if(agents != [], do: agents)
    }

    put(%{"source" => "session", "ended" => ended}, more)
  end

  @doc "The sub-agents of a decision that is being made, by run, after one more entry of the ledger (its number is `seq`)."
  def hear(agents, seq, %{"kind" => "run", "parent" => parent, "agent" => name}) when parent != nil,
    do: Map.put(agents, seq, %{"agent" => name, "run" => seq})

  def hear(agents, _seq, %{"kind" => "run_end", "run" => run} = e) when is_map_key(agents, run) do
    {ended, why} = if e["reason"] == "done", do: {"done", nil}, else: ended(e["reason"], {"failed", nil})
    more = %{"ended" => ended, "why" => why, "ms" => e["ms"], "tokens" => e["tokens"]}
    Map.update!(agents, run, &put(&1, more))
  end

  def hear(agents, _seq, %{"kind" => "step", "step" => "changes", "run" => run} = e) when is_map_key(agents, run) do
    names = for %{"repository" => name} <- List.wrap(e["changes"]), do: name
    Map.update!(agents, run, &Map.put(&1, "changed", names))
  end

  def hear(agents, _seq, _entry), do: agents

  defp ended(nil, otherwise), do: otherwise

  # the reason of a coding agent that passed a cap goes on with its patch, so only its first line is taken
  defp ended(reason, _otherwise) do
    why = reason |> String.split("\n", parts: 2) |> hd() |> String.slice(0, 200)

    cond do
      why == "interrupted" -> {"interrupted", why}
      String.starts_with?(why, @caps) -> {"capped", why}
      true -> {"failed", why}
    end
  end

  defp put(map, more), do: Map.merge(map, for({k, v} when v != nil <- more, into: %{}, do: {k, v}))
end
