defmodule Cascode.HandoffTest do
  use ExUnit.Case, async: true
  alias Cascode.{Environment, Handoff, Session, StubGateway}
  alias Cascode.System2.Loop

  @moduletag :tmp_dir

  defp environment(ctx, name, senses, levels, more \\ %{}, own \\ []) do
    name = "#{name}#{System.unique_integer([:positive])}"
    map = Map.merge(%{"name" => name, "senses" => senses, "levels" => levels}, more)
    start_supervised!({Environment, [from: map, ledger: Path.join(ctx.tmp_dir, name <> ".jsonl")] ++ own}, id: name)
    Environment.session(name)
  end

  defp text(names), do: %{"type" => "object", "properties" => Map.new(names, fn {k, t} -> {k, %{"type" => t}} end)}

  defp helper(ctx, replies) do
    {gateway, asked} = StubGateway.start(replies, Loop)
    senses = %{"tasks" => %{"from" => "post", "types" => %{"task" => %{"data" => text(text: "string") |> plain()}}}}

    model = %{
      "level" => "model",
      "gateway" => gateway,
      "model" => "cloud/haiku",
      "private" => false,
      "prompt" => "You write."
    }

    {environment(ctx, "writer", senses, [model]), asked}
  end

  defp plain(schema), do: schema |> JSON.encode!() |> JSON.decode!()

  @report %{n: "integer", from: "string", task: "string", text: "string", ok: "boolean"}

  defp desk(ctx, levels, tools \\ []) do
    senses = %{
      "person" => %{"from" => "person"},
      "helpers" => %{"from" => "post", "types" => %{"report" => %{"data" => plain(text(@report))}}}
    }

    environment(ctx, "desk", senses, levels, %{}, tools: tools)
  end

  @noted [
    %{
      "level" => "rules",
      "rules" => [%{"when" => %{"field" => "type", "eq" => "report"}, "action" => "noted", "confidence" => 1.0}]
    }
  ]

  test "a task goes to a helper, nobody waits, and the report comes back as an event", ctx do
    {writer, asked} = helper(ctx, [{:slow, "A bass that wobbles."}])
    desk = desk(ctx, @noted)
    handoff = start_supervised!({Handoff, to: %{"writer" => %{session: writer, about: "writes"}}, back: desk})

    assert {:ok, 1} = Handoff.give(handoff, "writer", " A slow bass. ")
    assert [%{n: 1, to: "writer", task: "A slow bass."}] = Handoff.open(handoff)
    assert {:error, "writer already works on this very task."} = Handoff.give(handoff, "writer", "A slow bass.")
    assert {:error, "There is no helper cook; there are writer."} = Handoff.give(handoff, "cook", "Soup.")
    assert {:error, "The task is empty."} = Handoff.give(handoff, "writer", "  ")

    data = report(desk)

    assert %{"n" => 1, "from" => "writer", "ok" => true, "task" => "A slow bass.", "text" => "A bass that wobbles."} =
             data

    assert Handoff.open(handoff) == []
    assert [%{"messages" => messages}] = asked.()
    assert List.last(messages)["content"] =~ "A slow bass."
  end

  test "a helper that comes to nothing says so, and more than it can do is refused", ctx do
    {writer, _} = helper(ctx, [{:status, 500}])
    {busy, _} = helper(ctx, [:hang])
    desk = desk(ctx, @noted)

    to = %{
      "writer" => %{session: writer, about: "writes"},
      "busy" => %{session: busy, about: "is slow"},
      "gone" => %{session: Environment.session("nobody"), about: "is not there"}
    }

    handoff = start_supervised!({Handoff, to: to, back: desk, most: 1})

    {:ok, 1} = Handoff.give(handoff, "busy", "One.")
    assert {:error, "busy already has 1 tasks. Wait for a report."} = Handoff.give(handoff, "busy", "Two.")
    {:ok, 2} = Handoff.give(handoff, "writer", "Three.")
    assert %{"n" => 2, "ok" => false, "text" => "It came to no answer: " <> _} = report(desk)
    {:ok, 3} = Handoff.give(handoff, "gone", "Four.")
    assert %{"n" => 3, "ok" => false, "text" => "The helper stopped."} = report(desk)
    assert [%{to: "busy"}] = Handoff.open(handoff)
  end

  test "a model hands over with a tool, and is asked again when the report is there", ctx do
    {writer, _} = helper(ctx, [{:slow, "Done: wobble."}])

    {gateway, asked} =
      StubGateway.start(
        [{"hand_over", %{"to" => "writer", "task" => "A wobble."}}, "The writer is on it.", "It is there now."],
        Loop
      )

    to = %{"writer" => %{session: writer, about: "writes pieces"}}
    name = :"handoff#{System.unique_integer([:positive])}"

    model = %{
      "level" => "model",
      "gateway" => gateway,
      "model" => "cloud/haiku",
      "private" => false,
      "tools" => ["hand_over"]
    }

    desk = desk(ctx, [model], [Handoff.tool(name, to)])
    start_supervised!({Handoff, name: name, to: to, back: desk})

    {:ok, id} = Session.say(desk, "Something that wobbles, please.")
    assert %{reply: "The writer is on it."} = Session.await(desk, id)
    assert %{"text" => "Done: wobble."} = report(desk)

    assert Enum.any?(
             hd(asked.())["tools"],
             &(&1["function"]["name"] == "hand_over" and &1["function"]["description"] =~ "writer: writes pieces")
           )

    # the one that asked goes on from the report
    until(fn -> length(asked.()) == 3 end)
    assert List.last(List.last(asked.())["messages"])["content"] =~ "Done: wobble."
  end

  defp until(fun, left \\ 100),
    do:
      if(fun.(),
        do: :ok,
        else:
          if(left > 0,
            do:
              (
                Process.sleep(20)
                until(fun, left - 1)
              ),
            else: flunk("it did not come")
          )
      )

  # the data of the next report that comes in there
  defp report(desk) do
    ledger = Session.loop(desk).ledger

    find = fn ->
      reports =
        for %{"entry" => %{"kind" => "event", "event" => %{"type" => "report", "data" => d}}} <-
              Cascode.Ledger.read(ledger.path),
            do: d

      Enum.at(reports, Process.get(:reports, 0))
    end

    until(find)
    data = find.()
    Process.put(:reports, Process.get(:reports, 0) + 1)
    data
  end
end
