defmodule Cascode.System2.Reply do
  @moduledoc "What a model said, read from an OpenAI-compatible chat completion, streamed or whole."

  @doc """
  `%{"text", "reasoning", "tool_calls" => [%{"name", "arguments"}], "finish", "usage" => %{"prompt", "completion"}}`;
  `"finish"` is the server's reason for stopping (`"length"`: the reply was cut off). Thinking that the server left in
  the text is not part of `"text"`: it is with `"reasoning"`.
  """
  def parse(body) do
    events =
      case Cascode.JSON.decode(body) do
        {:ok, %{} = whole} -> [whole]
        _ -> for "data:" <> data <- String.split(body, "\n"), {:ok, %{} = e} <- [Cascode.JSON.decode(data)], do: e
      end

    choices = for e <- events, %{} = c <- e["choices"] || [], do: c
    parts = for c <- choices, do: c["delta"] || c["message"] || %{}
    usage = Enum.find_value(Enum.reverse(events), & &1["usage"]) || %{}
    {thinking, text} = split(join(parts, ["content"]))

    %{
      "text" => text,
      "reasoning" => join(parts, ["reasoning_content", "reasoning"]) <> thinking,
      "tool_calls" => tool_calls(parts),
      "finish" => Enum.find_value(Enum.reverse(choices), & &1["finish_reason"]),
      "usage" => %{"prompt" => usage["prompt_tokens"], "completion" => usage["completion_tokens"]}
    }
  end

  @doc """
  Reads a streamed reply's text as it arrives: `{text, rest}` and more bytes in, the same out. `rest` is the start of a
  line whose end is still to come. Begin with `{"", ""}`. The text is as the server sends it: `answer/1` of it is what
  to show.
  """
  def more({text, rest}, data) do
    {rest, lines} = (rest <> data) |> String.split("\n") |> List.pop_at(-1)

    parts =
      for "data:" <> line <- lines,
          {:ok, %{"choices" => choices}} when is_list(choices) <- [Cascode.JSON.decode(line)],
          %{"delta" => %{} = delta} <- choices,
          do: delta

    {text <> join(parts, ["content"]), rest}
  end

  @doc "The text without the thinking that a server left in it."
  def answer(content), do: content |> split() |> elem(1)

  @doc "The reply as a message of the conversation: its text, and its calls, which have ids by now."
  def message(text, calls) do
    calls = for c <- calls, do: %{"id" => c["id"], "type" => "function", "function" => Map.delete(c, "id")}
    %{"role" => "assistant", "content" => text, "tool_calls" => calls}
  end

  # `{thinking, answer}`. Thinking is between <think> and </think> at the start, or all that comes before a </think> when
  # the server's template opened it in the prompt. That closing tag is alone on its line and outside a block of code, so
  # an answer that only mentions it stays whole
  defp split(content) do
    case String.trim_leading(content) do
      "<think>" <> rest ->
        case String.split(rest, "</think>", parts: 2) do
          [thinking, answer] -> {thinking, String.trim_leading(answer)}
          [thinking] -> {thinking, ""}
        end

      _ ->
        with [thinking, answer] <- String.split(content, ~r/^[ \t]*<\/think>[ \t\r]*$/m, parts: 2),
             false <- String.contains?(thinking, "<think>"),
             1 <- rem(length(String.split(thinking, "```")), 2) do
          {thinking, String.trim_leading(answer)}
        else
          _ -> {"", content}
        end
    end
  end

  # a server that sends the reasoning under both names sends it once here
  defp join(parts, keys) do
    for(p <- parts, text = Enum.find_value(keys, &p[&1]), is_binary(text), do: text) |> Enum.join()
  end

  # a streamed call's name comes first and its arguments in pieces, all under the call's index
  defp tool_calls(parts) do
    for(p <- parts, {c, at} <- Enum.with_index(p["tool_calls"] || []), do: {c["index"] || at, c["function"] || %{}})
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
    |> Enum.sort()
    |> Enum.map(fn {_, fs} ->
      %{"name" => Enum.map_join(fs, &(&1["name"] || "")), "arguments" => Enum.map_join(fs, &(&1["arguments"] || ""))}
    end)
  end
end
