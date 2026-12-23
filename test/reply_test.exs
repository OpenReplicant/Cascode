defmodule Cascode.System2.ReplyTest do
  use ExUnit.Case, async: true

  alias Cascode.JSON
  alias Cascode.System2.Reply

  defp whole(message), do: Reply.parse(JSON.encode!(%{"choices" => [%{"message" => message}]}))
  defp parse(content), do: Map.take(whole(%{"content" => content}), ["text", "reasoning"])

  test "reasoning in its own field is not the text" do
    reply = whole(%{"content" => "Four.", "reasoning_content" => "2 and 2"})
    assert %{"text" => "Four.", "reasoning" => "2 and 2"} = reply
  end

  test "thinking left in the text, with both tags or only the closing one, is reasoning" do
    assert parse("<think>\n2 and 2\n</think>\n\nFour.") == %{"text" => "Four.", "reasoning" => "\n2 and 2\n"}
    assert parse("2 and 2\n</think>\n\nFour.") == %{"text" => "Four.", "reasoning" => "2 and 2\n"}
    # cut off while thinking: there is no answer
    assert parse("<think>2 and") == %{"text" => "", "reasoning" => "2 and"}
  end

  test "an answer that mentions the tags stays whole" do
    for text <- [
          "A model ends its thinking with </think> and then answers.",
          "Write `<think>` and `</think>` around it.",
          "```\n<think>\nx\n</think>\n```",
          "The tags:\n```\n</think>\n```"
        ] do
      assert parse(text) == %{"text" => text, "reasoning" => ""}
    end
  end

  test "a streamed reply shows no thinking between the tags, however it is cut" do
    events =
      for piece <- ["<think>2 and", " 2</th", "ink>Fo", "ur."],
          do: "data: " <> JSON.encode!(%{"choices" => [%{"delta" => %{"content" => piece}}]}) <> "\n"

    shown =
      events
      |> Enum.scan({"", ""}, fn event, said -> Reply.more(said, event) end)
      |> Enum.map(fn {content, _} -> Reply.answer(content) end)

    assert shown == ["", "", "Fo", "Four."]
    assert Reply.parse(Enum.join(events))["text"] == "Four."
  end
end
