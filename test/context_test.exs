defmodule Cascode.ContextTest do
  use ExUnit.Case, async: true

  alias Cascode.JSON
  alias Cascode.System2.Context

  @tools [%{"function" => %{"name" => "read"}}]

  # the conversation a backend sends at turn n: n - 1 calls, each with a result of `size` characters
  defp request(n, size) do
    turns =
      for i <- 1..(n - 1)//1 do
        call = %{"id" => "c#{i}", "function" => %{"name" => "read", "arguments" => ~s({"path":"f#{i}"})}}
        said = %{"role" => "assistant", "content" => "step #{i}", "reasoning_content" => "hm", "tool_calls" => [call]}
        result = "#{i}:" <> String.duplicate("x", size) <> "\n[ledger #{i * 10}]"
        [said, %{"role" => "tool", "tool_call_id" => "c#{i}", "content" => result}]
      end

    task = [%{"role" => "system", "content" => "the backend's"}, %{"role" => "user", "content" => "task"}]
    %{"messages" => task ++ Enum.concat(turns), "tools" => @tools}
  end

  defp run(left), do: %{prompt: "ours", goal: "task", turns_left: left, unknown_tool: &"no #{&1}"}

  # what the model sees at turns 1 to n, one after the other, as in a run
  defp play(ctx, n, size) do
    {seen, ctx} =
      Enum.map_reduce(1..n, ctx, fn i, ctx ->
        {%{"messages" => messages}, ctx} = Context.rewrite(ctx, request(i, size), run(50 - i))
        {messages, ctx}
      end)

    {seen, ctx}
  end

  test "the start never changes, and between passes only the tail does" do
    {seen, ctx} = play(Context.new(limit: 6000), 30, 500)
    assert Enum.all?(seen, &match?([%{"content" => "ours"}, %{"content" => "task"} | _], &1))

    # turns whose request keeps all of the one before it but the scratchpad: the server's cache covers them
    kept =
      Enum.zip(seen, tl(seen))
      |> Enum.count(fn {a, b} -> List.starts_with?(b, Enum.drop(a, if(length(a) > 2, do: -1, else: 0))) end)

    assert kept >= 20
    assert ctx.shortened > 0
  end

  test "it stays near the limit, and the newest result is always whole" do
    {seen, _} = play(Context.new(limit: 6000), 40, 500)

    for {messages, n} <- Enum.with_index(seen, 1), n > 1 do
      assert String.length(JSON.encode!(messages)) < 6000 + 4000
      newest = messages |> Enum.filter(&(&1["role"] == "tool")) |> List.last()
      assert String.length(newest["content"]) > 500
    end
  end

  test "a shortened result says where its full text is, and the scratchpad lists what was done" do
    {seen, _} = play(Context.new(limit: 2500), 5, 500)
    messages = List.last(seen)
    results = for %{"role" => "tool"} = m <- messages, do: m["content"]
    assert Enum.any?(results, &(&1 =~ ~r/^\[shortened from 5\d\d characters: .*ledger \{"seq": \d+\}\]$/))
    assert List.last(messages)["content"] =~ ~s|- read {"path":"f1"} (ledger 10)|
  end

  test "the scratchpad is there only when it says something, and never repeats the task to a model that has it" do
    sent = fn n, left ->
      Context.new() |> Context.rewrite(request(n, 5), run(left)) |> elem(0) |> Map.get("messages")
    end

    assert [_, %{"content" => "task"}] = sent.(1, 1)
    assert %{"role" => "tool"} = List.last(sent.(3, 10))
    assert List.last(sent.(3, 3))["content"] == "[Scratchpad, kept by the harness]\nTurns left: 3."
    assert List.last(sent.(3, 1))["content"] =~ "last turn"
  end

  test "a conversation before the task is part of it: never shortened, never counted as a turn" do
    {%{"messages" => before}, _} = Context.rewrite(Context.new(), request(4, 3000), run(9))
    later = [%{"role" => "user", "content" => "next"}, %{"role" => "assistant", "content" => "a"}]
    request = %{"messages" => tl(before) ++ later, "tools" => @tools}
    {%{"messages" => messages}, ctx} = Context.rewrite(Context.new(limit: 500), request, Map.put(run(9), :start, 8))
    assert messages == before ++ later
    assert ctx.sent == tl(messages)
  end

  test "without shortening, the oldest turns drop out and the rest stay whole" do
    {seen, ctx} = play(Context.new(limit: 6000, shorten: false), 30, 500)
    assert ctx.dropped > 0 and ctx.shortened == 0
    refute JSON.encode!(List.last(seen)) =~ "shortened from"
  end

  test "reasoning goes, the decision stays, and a guessed tool gets the guard's message" do
    request = put_in(request(2, 5), ["tools"], [%{"function" => %{"name" => "other"}}])
    {%{"messages" => [_, _, said, result]}, _} = Context.rewrite(Context.new(), request, run(5))
    assert said["content"] == "step 1"
    refute Map.has_key?(said, "reasoning_content")
    assert result["content"] == "no read"
  end
end
