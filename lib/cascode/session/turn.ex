defmodule Cascode.Session.Turn do
  @moduledoc """
  One event (a person's message, or another source's) and what was done about it, as `Cascode.Session` shows it: a map made from the ledger's
  lines, so it is the same while it happens and when it is read again after a restart.

  - `id`, `text`, `state` (`:waiting`, `:working`, `:answered`, `:interrupted` or `:failed`); `source`, `type` and
    `subject`, its event's (`"person"` and `"message"` for a message); `text`, the message, or a few words that name the
    event (`Cascode.Event.label/1`); `event`, the number of its entry `event` in the ledger;
  - `reply`, or `why` there is none; `said`, the reply as far as it is written, and `doing`, what it is at, while it works;
  - `decision`, its number in the ledger, with the `tier` that answered and its `confidence`; `run`, System 2's run, if any;
    and `took`, what the decision's `by` says of the model, steps, tokens, cost and time;
  - `at`, when its event came; `action`, the decision's, and `tried`, what each level asked said of it (`Cascode`);
  - `did`, what came of the action, in an environment that does more than reply (`Cascode.Environment.Actions`):
    `%{state, result}`, with the state `:working`, `:done` or `:failed`; else `nil`;
  - `rating`, a person's word on it: `"good"`, `"bad"` or `nil`; what anything else says of it is in the ledger only;
  - `steps`, oldest first: `%{id, kind, run, name, with, out, state, ms, tokens, child}`. `id` is the step's number in the
    ledger, which has it whole; `kind` is `:model`, `:tool`, `:agent`, `:changes`, `:gap` or `:blocked`; `run` is the run
    it belongs to, and an `:agent`'s `child` the run it is. `with` and `out` are cut.
  """

  @chars 600
  @working [:waiting, :working]

  @doc "A turn that waits; `about` has the event's `source`, `type` and `subject` (a person's message without them)."
  def new(id, text, about \\ %{}) do
    none =
      Map.from_keys(~w(reply said why doing decision tier confidence run rating mark event subject at action did)a, nil)

    kind = %{source: about["source"] || "person", type: about["type"] || "message", subject: about["subject"]}
    Map.merge(none, Map.merge(kind, %{id: id, text: text, state: :waiting, steps: [], took: %{}, tried: []}))
  end

  @doc "Whether it is a person's message."
  def person?(turn), do: turn.source == "person" and turn.type == "message"

  @doc "Its event's attributes, as a filter (`Cascode.Event.Filter`) sees them."
  def about(turn),
    do:
      for(
        {k, v} when is_binary(v) <- [source: turn.source, type: turn.type, subject: turn.subject],
        into: %{},
        do: {to_string(k), v}
      )

  @doc "The same turn, as it was before anything was done about it."
  def again(turn), do: %{new(turn.id, turn.text, about(turn)) | event: turn.event, at: turn.at}

  def ended?(turn), do: turn.state not in @working

  @doc "The turn of an event that was dropped, since it came or waited too long."
  def old(turn), do: %{turn | state: :interrupted, why: "too old", doing: nil}

  @doc "The turn without an answer, for good."
  def fail(turn, why), do: %{turn | state: :failed, why: why, doing: nil}

  @doc """
  The turns that a ledger's lines hold since the last conversation began, numbered from `first`. Another source's event
  that was not decided waits again; a message that was being worked on is there without an answer.
  """
  def restore(lines, first) do
    acc = Enum.reduce(lines, %{turns: [], open: nil, events: %{}, first: first}, &again/2)

    for t <- Enum.reverse(acc.turns) do
      cond do
        ended?(t) -> t
        person?(t) -> fail(t, "stopped before it was answered")
        true -> again(t)
      end
    end
  end

  # what came of a decision's action; it may be an event of its own too
  defp again(%{"entry" => %{"kind" => kind, "after" => seq} = entry} = line, acc) when kind in ~w(event action) do
    acc = %{acc | turns: Enum.map(acc.turns, &if(&1.decision == seq, do: see(&1, line), else: &1))}

    if kind == "action" or entry["noted"],
      do: acc,
      else: again(%{line | "entry" => Map.delete(entry, "after")}, acc)
  end

  defp again(%{"entry" => entry} = line, acc) do
    case entry do
      %{"kind" => "conversation"} ->
        turns = Enum.filter(acc.turns, &(not person?(&1) and not ended?(&1)))
        %{acc | turns: turns, open: Enum.find_value(turns, &(&1.id == acc.open && acc.open))}

      %{"kind" => "event", "event" => %{"source" => "person", "type" => "message", "data" => %{"text" => text}}} ->
        add_turn(acc, %{new(next_id(acc), text) | event: line["seq"], at: line["at"]}, line["seq"])

      %{"kind" => "event", "event" => %{"type" => _, "source" => _} = event} ->
        turn = %{new(next_id(acc), Cascode.Event.label(event), event) | event: line["seq"], at: line["at"]}
        add_turn(acc, turn, line["seq"])

      %{"kind" => "dropped", "event" => seq, "why" => "too old"} ->
        on(acc, acc.events[seq], &old/1)

      %{"kind" => "dropped", "event" => seq} ->
        id = acc.events[seq]
        %{acc | turns: Enum.reject(acc.turns, &(&1.id == id)), events: Map.delete(acc.events, seq)}

      # a message put back goes again as a turn of its own, on the same event
      %{"kind" => "decision", "event" => seq} when is_map_key(acc.events, seq) ->
        open = acc.open && Enum.find(acc.turns, &(&1.id == acc.open))
        on(acc, if(open && open.event in [seq, nil], do: open.id, else: acc.events[seq]), line)

      # a message of the conversation before ends in this one: it was being worked on when this one began
      %{"kind" => "decision", "by" => %{"run" => _}} when acc.open == nil ->
        acc

      %{"kind" => kind, "input" => input} when kind in ~w(run decision) and is_map(input) ->
        begun(acc, kind, said(input), line)

      %{"kind" => "outcome", "decision" => seq} ->
        %{acc | turns: Enum.map(acc.turns, &if(&1.decision == seq, do: see(&1, line), else: &1))}

      _ when acc.open != nil ->
        on(acc, acc.open, line)

      _ ->
        acc
    end
  end

  # a run, or a decision without one, begins a turn: an event's that waited, or one of its own
  defp begun(acc, "decision", _said, line) when acc.open != nil, do: on(acc, acc.open, line)
  defp begun(acc, _kind, nil, line), do: if(acc.open, do: on(acc, acc.open, line), else: acc)

  defp begun(acc, _kind, {text, about}, line) do
    acc = if acc.open, do: on(acc, acc.open, &fail(&1, "stopped before it was answered")), else: acc
    oldest = Enum.reverse(acc.turns)

    waited =
      if about == %{},
        do: Enum.find(oldest, &(&1.state == :waiting and person?(&1) and &1.text == text)),
        else: Enum.find(oldest, &(&1.state == :waiting and not person?(&1) and about(&1) == about))

    # the messages before it that waited went along with it, as said
    acc =
      if waited && person?(waited),
        do:
          Enum.reduce(oldest, acc, fn t, acc ->
            if person?(t) and t.state == :waiting and t.id < waited.id,
              do: on(acc, t.id, &%{&1 | state: :interrupted}),
              else: acc
          end),
        else: acc

    acc =
      if waited,
        do: on(acc, waited.id, &%{&1 | state: :working}),
        else: add_turn(acc, %{new(next_id(acc), text, about) | state: :working}, nil)

    id = if waited, do: waited.id, else: hd(acc.turns).id
    on(%{acc | open: id}, id, line)
  end

  defp add_turn(acc, turn, nil), do: %{acc | turns: [turn | acc.turns]}
  defp add_turn(acc, turn, seq), do: %{acc | turns: [turn | acc.turns], events: Map.put(acc.events, seq, turn.id)}
  defp next_id(acc), do: acc.first + length(acc.turns)

  # a line, or a change, about turn `id`; the turn that was being worked on is no longer once it has ended
  defp on(acc, id, change) do
    change = if is_function(change), do: change, else: &see(&1, change)
    turns = Enum.map(acc.turns, &if(&1.id == id, do: change.(&1), else: &1))
    open = if acc.open == id and Enum.any?(turns, &(&1.id == id and ended?(&1))), do: nil, else: acc.open
    %{acc | turns: turns, open: open}
  end

  # what a turn began with: a person's message, or an event without what told it apart
  defp said(%{"text" => text}) when is_binary(text), do: {text, %{}}

  defp said(%{"type" => type, "source" => source} = input) when is_binary(type) and is_binary(source),
    do: {Cascode.Event.label(input), Map.take(input, ~w(source type subject))}

  defp said(_), do: nil

  @doc "The turn after one more line of the ledger that is about it."
  # checks are written beside whatever is being worked on, and are no step of it
  def see(turn, %{"entry" => %{"kind" => kind}}) when kind in ~w(check stopped resumed), do: turn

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
    t = %{t | action: e["action"], tried: e["tried"] || []}
    t = if is_integer(e["event"]), do: %{t | event: e["event"]}, else: t

    cond do
      e["action"] -> %{t | state: :answered, reply: by["text"] || e["action"], said: nil}
      by["reason"] == "interrupted" -> %{t | state: :interrupted}
      true -> fail(t, by["reason"] || "every tier abstained")
    end
  end

  # one that names no source is from before they had to
  defp entry(t, "outcome", %{"outcome" => %{"result" => rating} = o}, _seq, _ms) when rating in ~w(good bad),
    do: if(o["source"] in [nil, "person"], do: %{t | rating: rating}, else: t)

  defp entry(t, "action", _e, _seq, _ms), do: %{t | did: %{state: :working, result: nil}}

  defp entry(t, "event", %{"after" => _, "event" => %{"type" => type} = event}, _seq, _ms),
    do: %{t | did: %{state: state(type == "action.done"), result: event["data"]["result"]}}

  defp entry(t, _kind, _e, _seq, _ms), do: t

  @doc "The turn after an event of `Cascode.Hooks`, for what no line of the ledger says: what is being done right now."
  def hear(%{run: run} = t, %{"event" => "ModelText", "run" => run, "text" => text}), do: %{t | said: text}
  def hear(t, %{"event" => "PreModelCall"}), do: %{t | doing: "thinking"}

  def hear(t, %{"event" => "PreToolUse", "tool" => tool} = e) do
    case {tool, e["arguments"]} do
      {"remind", _} -> %{t | doing: "looking in memory"}
      {"now", _} -> %{t | doing: "looking at what this touches on"}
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
