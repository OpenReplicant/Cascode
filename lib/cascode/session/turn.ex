defmodule Cascode.Session.Turn do
  @moduledoc """
  One message of a conversation and what was done about it, as `Cascode.Session` shows it: a map made from the ledger's
  lines, so it is the same while it happens and when it is read again after a restart.

  - `id`, `text`, `state` (`:waiting`, `:working`, `:answered`, `:interrupted` or `:failed`); `source` and `type`, `nil` for a
    person's message, else its event's, and `text` a few words that name the event (`Cascode.Event.label/1`);
  - `reply`, or `why` there is none; `said`, the reply as far as it is written, and `doing`, what it is at, while it works;
  - `decision`, its number in the ledger, with the `tier` that answered and its `confidence`; `run`, System 2's run, if any;
    and `took`, what the decision's `by` says of the model, steps, tokens, cost and time;
  - `rating`, a person's word on it: `"good"`, `"bad"` or `nil`;
  - `steps`, oldest first: `%{id, kind, run, name, with, out, state, ms, tokens, child}`. `id` is the step's number in the
    ledger, which has it whole; `kind` is `:model`, `:tool`, `:agent`, `:changes`, `:gap` or `:blocked`; `run` is the run
    it belongs to, and an `:agent`'s `child` the run it is. `with` and `out` are cut.
  """

  @chars 600
  @working [:waiting, :working]

  def new(id, text, event \\ %{}) do
    none = Map.from_keys(~w(reply said why doing decision tier confidence run rating mark)a, nil)
    about = %{source: event["source"], type: event["type"]}
    Map.merge(none, Map.merge(about, %{id: id, text: text, state: :waiting, steps: [], took: %{}}))
  end

  def ended?(turn), do: turn.state not in @working

  @doc "The turn without an answer, for good."
  def fail(turn, why), do: %{turn | state: :failed, why: why, doing: nil}

  @doc "The turns that a ledger's lines hold since the last conversation began, numbered from `first`."
  def restore(lines, first) do
    lines
    |> Enum.reduce([], fn
      %{"entry" => %{"kind" => "conversation"}}, _ -> []
      line, turns -> again(turns, line, first)
    end)
    |> case do
      # it was being worked on when the loop stopped
      [last | before] ->
        Enum.reverse([if(ended?(last), do: last, else: fail(last, "stopped before it was answered")) | before])

      [] ->
        []
    end
  end

  defp again(turns, %{"entry" => entry} = line, first) do
    open = match?([%{state: :working} | _], turns)

    case {entry, turns} do
      # a message of the conversation before ends in this one: it was being worked on when this one began
      {%{"kind" => "decision", "by" => %{"run" => _}}, _} when not open ->
        turns

      {%{"kind" => kind, "input" => input}, _} when kind in ~w(run decision) and is_map(input) ->
        case said(input) do
          {text, event} ->
            turns =
              case turns do
                [last | before] when open and kind == "run" -> [fail(last, "stopped before it was answered") | before]
                _ -> turns
              end

            if open and kind == "decision",
              do: first_seen(turns, line),
              else: [see(%{new(first + length(turns), text, event) | state: :working}, line) | turns]

          nil ->
            if open, do: first_seen(turns, line), else: turns
        end

      {%{"kind" => "outcome", "decision" => seq}, _} ->
        Enum.map(turns, &if(&1.decision == seq, do: see(&1, line), else: &1))

      {_, [_ | _]} when open ->
        first_seen(turns, line)

      _ ->
        turns
    end
  end

  defp first_seen([last | before], line), do: [see(last, line) | before]

  # what a turn began with: a person's message, or an event without what told it apart
  defp said(%{"text" => text}) when is_binary(text), do: {text, %{}}

  defp said(%{"type" => type, "source" => source} = input) when is_binary(type) and is_binary(source),
    do: {Cascode.Event.label(input), input}

  defp said(_), do: nil

  @doc "The turn after one more line of the ledger that is about it."
  def see(turn, %{"seq" => seq, "at" => at, "entry" => entry}) do
    {:ok, at, _} = DateTime.from_iso8601(at)
    at = DateTime.to_unix(at, :millisecond)
    turn |> entry(entry["kind"], entry, seq, at - (turn.mark || at)) |> Map.put(:mark, at)
  end

  defp entry(t, "run", %{"parent" => parent} = e, seq, _ms),
    do: add(t, seq, :agent, %{run: parent, name: e["agent"], with: cut(e["task"]), state: :working, child: seq})

  defp entry(t, "run", _e, seq, _ms), do: %{t | run: seq}

  defp entry(t, "step", %{"step" => "model"} = e, seq, ms) do
    tokens = for {_, n} when is_integer(n) <- e["usage"] || %{}, do: n
    calls = for %{"name" => name} <- e["tool_calls"] || [], do: name
    about = %{run: e["run"], name: "model", out: cut(e["error"] || e["text"]), ms: ms, tokens: Enum.sum(tokens)}
    add(t, seq, :model, Map.merge(about, %{with: Enum.join(calls, ", "), state: state(is_nil(e["error"]))}))
  end

  defp entry(t, "step", %{"step" => tool} = e, seq, ms) when tool in ~w(tool backend_tool) do
    done = %{
      run: e["run"],
      name: e["tool"],
      with: cut(e["arguments"]),
      out: cut(e["result"]),
      state: state(e["ok"]),
      ms: ms
    }

    # a sub-agent has a step of its own, which its report completes
    reported =
      e["tool"] == "delegate" && Enum.find(t.steps, &(&1.kind == :agent and &1.run == e["run"] and &1.out == nil))

    if reported, do: change(t, reported.id, %{out: done.out}), else: add(t, seq, :tool, done)
  end

  defp entry(t, "step", %{"step" => "changes"} = e, seq, _ms) do
    names = for %{"repository" => name} <- List.wrap(e["changes"]), do: name
    add(t, seq, :changes, %{run: e["run"], name: "changes", with: Enum.join(names, ", ")})
  end

  defp entry(t, "step", %{"step" => "permission"} = e, seq, _ms),
    do: add(t, seq, :blocked, %{run: e["run"], name: "permission", with: cut(e["asked"]), state: :failed})

  defp entry(t, "gap", e, seq, _ms), do: add(t, seq, :gap, %{run: e["run"], name: "missing", out: cut(e["gap"])})

  defp entry(t, "blocked", e, seq, _ms),
    do: add(t, seq, :blocked, %{run: e["run"], name: e["event"], out: cut(e["reason"]), state: :failed})

  defp entry(t, "run_end", %{"run" => run} = e, _seq, _ms) when run != nil do
    done? = e["reason"] == "done"
    change = %{state: state(done?), ms: e["ms"], tokens: e["tokens"]}
    change(t, run, if(done?, do: change, else: Map.put(change, :out, e["reason"])))
  end

  defp entry(t, "decision", e, seq, _ms) do
    by = e["by"] || %{}
    took = Map.take(by, ~w(model class profile steps tokens cost ms))
    t = %{t | decision: seq, tier: e["tier"], confidence: e["confidence"], took: took, doing: nil}

    cond do
      e["action"] -> %{t | state: :answered, reply: by["text"] || e["action"], said: nil}
      by["reason"] == "interrupted" -> %{t | state: :interrupted}
      true -> fail(t, by["reason"] || "every tier abstained")
    end
  end

  defp entry(t, "outcome", %{"outcome" => %{"result" => rating}}, _seq, _ms) when rating in ~w(good bad),
    do: %{t | rating: rating}

  defp entry(t, _kind, _e, _seq, _ms), do: t

  @doc "The turn after an event of `Cascode.Hooks`, for what no line of the ledger says: what is being done right now."
  def hear(%{run: run} = t, %{"event" => "ModelText", "run" => run, "text" => text}), do: %{t | said: text}
  def hear(t, %{"event" => "PreModelCall"}), do: %{t | doing: "thinking"}

  def hear(t, %{"event" => "PreToolUse", "tool" => tool} = e) do
    case {tool, e["arguments"]} do
      {"remind", _} -> %{t | doing: "looking in memory"}
      {"delegate", %{"agent" => agent}} -> %{t | doing: "handing over to the #{agent}"}
      {"use_tool", %{"name" => name}} when is_binary(name) -> %{t | doing: "using #{name}"}
      _ -> %{t | doing: "using #{tool}"}
    end
  end

  def hear(t, _), do: t

  defp add(t, id, kind, about) do
    step = Map.merge(%{id: id, kind: kind, with: nil, out: nil, state: :done, ms: nil, tokens: nil, child: nil}, about)
    %{t | steps: t.steps ++ [step]}
  end

  defp change(t, id, change), do: %{t | steps: Enum.map(t.steps, &if(&1.id == id, do: Map.merge(&1, change), else: &1))}

  defp state(true), do: :done
  defp state(_), do: :failed

  @doc "A text, or anything else as JSON, short enough to show."
  def cut(nil), do: nil
  def cut(text) when is_binary(text) and byte_size(text) <= @chars, do: text

  def cut(text) when is_binary(text),
    do: if(String.length(text) > @chars, do: String.slice(text, 0, @chars) <> " [cut]", else: text)

  def cut(other), do: other |> Cascode.JSON.encode!() |> cut()
end
