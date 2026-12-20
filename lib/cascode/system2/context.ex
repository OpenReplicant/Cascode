defmodule Cascode.System2.Context do
  @moduledoc """
  The context manager: rewrites each chat request between System 2's backend and the model, so the model sees a short,
  clean context and the server's prefix cache keeps working.

  A backend sends the whole conversation with every request. `rewrite/3` turns it into three zones:

  - **the stable prefix**: Cascode's system prompt in place of the backend's, the tools, and the task. It never changes
    during a run;
  - **the settled middle**: earlier turns without their reasoning. When the conversation passes `:limit` characters,
    one pass shortens every tool result a later turn has acted on to a line that says where its full text is in the
    ledger; if that frees too little, the oldest turns drop out until half the limit is in use. Between passes the
    middle stays as it was, so one cache miss covers many turns;
  - **the live tail**: the newest turns in full, then the scratchpad, when there is something to say: the goal and what
    has been done, once some turns are no longer shown in full, and how many turns are left, in the last three.

  Settings: `:limit` (characters of conversation, default 48,000, about 12,000 tokens), `:keep` (the newest turns
  always kept in full, default 1: the results the model has not acted on yet), `:summary` (characters of a result
  its short line quotes, default 120) and `:shorten` (default true; false only drops the oldest turns, as StreamingLLM
  does).
  """

  alias Cascode.JSON

  defstruct limit: 48_000, keep: 1, summary: 120, shorten: true, shortened: 0, dropped: 0, sent: []

  def new(opts \\ []), do: struct!(__MODULE__, opts)

  @doc """
  Rewrites a chat request. `run` is `%{prompt:, goal:, turns_left:, unknown_tool:}`; `unknown_tool` makes the message
  for a call to a tool that was not advertised, in place of the backend's. `:start`, when the run knows it, is how many
  messages the task is: a conversation that came before it is part of it, and stays as it is. Without it, the task is
  everything before the model's first turn. Returns the request and the new state, whose `sent` is the conversation as the
  model sees it, without the prompt and the scratchpad.
  """
  def rewrite(%__MODULE__{} = ctx, %{"messages" => messages} = request, run) do
    {first, rest} = messages |> Enum.reject(&(&1["role"] in ["system", "developer"])) |> split_first(run[:start])
    known = for t <- request["tools"] || [], do: t["function"]["name"]
    turns = rest |> turns() |> Enum.map(&clean(&1, known, run.unknown_tool))
    ctx = make_room(ctx, turns)
    shown = show(ctx, turns)

    sent = first ++ Enum.concat(shown)
    messages = [%{"role" => "system", "content" => run.prompt} | sent] ++ scratchpad(ctx, turns, run)
    {Map.put(request, "messages", messages), %{ctx | sent: sent}}
  end

  defp split_first(messages, start) when is_integer(start), do: Enum.split(messages, start)
  defp split_first(messages, nil), do: Enum.split_while(messages, &(&1["role"] != "assistant"))

  # a turn is an assistant message and what came back from it
  defp turns(messages) do
    messages
    |> Enum.chunk_while(
      [],
      fn
        %{"role" => "assistant"} = m, [] -> {:cont, [m]}
        %{"role" => "assistant"} = m, turn -> {:cont, Enum.reverse(turn), [m]}
        m, turn -> {:cont, [m | turn]}
      end,
      fn turn -> {:cont, Enum.reverse(turn), []} end
    )
    |> Enum.reject(&(&1 == []))
  end

  defp clean([assistant | results], known, unknown_tool) do
    guessed =
      for %{"id" => id, "function" => %{"name" => name}} <- assistant["tool_calls"] || [],
          name not in known,
          into: %{},
          do: {id, name}

    results =
      for r <- results do
        name = guessed[r["tool_call_id"]]
        if name, do: Map.put(r, "content", unknown_tool.(name)), else: r
      end

    [Map.drop(assistant, ["reasoning_content", "reasoning", "reasoning_details"]) | results]
  end

  defp make_room(ctx, turns) do
    settled = max(length(turns) - ctx.keep, 0)

    if size(show(ctx, turns)) <= ctx.limit do
      ctx
    else
      ctx = if ctx.shorten, do: %{ctx | shortened: settled}, else: ctx
      if size(show(ctx, turns)) > ctx.limit * 3 / 4, do: drop(ctx, turns, settled), else: ctx
    end
  end

  defp drop(ctx, turns, settled) do
    if ctx.dropped < settled and size(show(ctx, turns)) > ctx.limit / 2,
      do: drop(%{ctx | dropped: ctx.dropped + 1}, turns, settled),
      else: ctx
  end

  defp show(ctx, turns) do
    for {turn, n} <- Enum.with_index(turns), n >= ctx.dropped do
      if n < ctx.shortened, do: Enum.map(turn, &shorten(&1, ctx.summary)), else: turn
    end
  end

  defp shorten(%{"role" => "tool"} = message, summary) do
    text = text(message)

    if String.length(text) <= summary + 120 do
      message
    else
      start = text |> String.slice(0, summary) |> String.replace(~r/\s+/, " ")
      Map.put(message, "content", "[shortened from #{String.length(text)} characters: #{start}...#{pointer(text)}]")
    end
  end

  defp shorten(message, _), do: message

  # a tool's result ends with the ledger entry that holds its full text (Cascode.System2.Tools)
  defp pointer(text) do
    case seq(text) do
      nil -> ""
      seq -> ~s| Full text: ledger {"seq": #{seq}}|
    end
  end

  defp seq(text) do
    case Regex.run(~r/\[ledger (\d+)\]\s*\z/, text) do
      [_, seq] -> seq
      _ -> nil
    end
  end

  # on the first turn the task is right there, and said again it was answered by saying it again
  defp scratchpad(_ctx, [], _run), do: []

  defp scratchpad(ctx, turns, run) do
    hidden = Enum.take(turns, max(ctx.dropped, ctx.shortened))

    done =
      for [assistant | results] <- hidden, call <- assistant["tool_calls"] || [] do
        result = Enum.find(results, %{}, &(&1["tool_call_id"] == call["id"]))
        at = if s = seq(text(result)), do: " (ledger #{s})", else: ""
        "- #{call["function"]["name"]} #{String.slice(call["function"]["arguments"] || "", 0, 100)}#{at}"
      end

    left =
      if run.turns_left <= 1,
        do: "This is your last turn: answer now with what you have, without calling a tool.",
        else: "Turns left: #{run.turns_left}."

    goal = ["Goal: " <> String.slice(run.goal, 0, 500), "Done earlier:" | Enum.take(done, -20)]
    lines = if(done == [], do: [], else: goal) ++ if(run.turns_left <= 3, do: [left], else: [])
    text = Enum.join(["[Scratchpad, kept by the harness]" | lines], "\n")
    if lines == [], do: [], else: [%{"role" => "user", "content" => text}]
  end

  defp size(turns), do: turns |> JSON.encode!() |> String.length()

  defp text(%{"content" => text}) when is_binary(text), do: text
  defp text(%{"content" => parts}) when is_list(parts), do: Enum.map_join(parts, "\n", &(&1["text"] || ""))
  defp text(_), do: ""
end
