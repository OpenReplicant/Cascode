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
    assert [%{n: 1, to: "writer", task: "A slow bass.", state: :working}] = Handoff.tasks(handoff)
    assert {:error, "writer already works on that (task 1)." <> _} = Handoff.give(handoff, "writer", "A slow bass.")
    assert {:error, "There is no helper cook; there are writer."} = Handoff.give(handoff, "cook", "Soup.")
    assert {:error, "The task is empty."} = Handoff.give(handoff, "writer", "  ")

    data = report(desk)

    assert %{"n" => 1, "from" => "writer", "ok" => true, "task" => "A slow bass.", "text" => "A bass that wobbles."} =
             data

    assert [%{n: 1, state: :completed, report: "A bass that wobbles."}] = Handoff.tasks(handoff)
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
    assert [%{to: "busy", state: :working}, %{n: 3, state: :failed}, %{n: 2, state: :failed}] = Handoff.tasks(handoff)
    assert "task 1, One.: working (busy, " <> _ = Handoff.overview(handoff)
  end

  test "the same thing in other words is not given away twice", ctx do
    {writer, _} = helper(ctx, [:hang])

    handoff =
      start_supervised!(
        {Handoff, to: %{"writer" => %{session: writer, about: "writes"}}, back: desk(ctx, @noted), most: 3}
      )

    {:ok, 1} = Handoff.give(handoff, "writer", "A bass for riddim.", "riddim")

    assert {:error, "writer already works on that (task 1)." <> _} =
             Handoff.give(handoff, "writer", "Drums, 140 bpm.", "Riddim style")

    assert {:ok, 2} = Handoff.give(handoff, "writer", "Something else.", "wobble bass")
    assert {:ok, 3} = Handoff.give(handoff, "writer", "And that.", "")
    assert [%{about: ""}, %{about: "wobble bass"}, %{about: "riddim"}] = Handoff.tasks(handoff)
  end

  test "a task can be opened: what was asked, what was done so far, and the report", ctx do
    play = %{
      name: "play",
      description: "Plays it.",
      parameters: %{"type" => "object"},
      for: [:open],
      run: fn _ -> {:ok, "It squeaks."} end
    }

    {gateway, _} = StubGateway.start([{"play", %{}}, "I kept the squeaky bass."], Loop)
    senses = %{"tasks" => %{"from" => "post", "types" => %{"task" => %{"data" => plain(text(text: "string"))}}}}

    model = %{
      "level" => "model",
      "gateway" => gateway,
      "model" => "cloud/haiku",
      "private" => false,
      "prompt" => "You write.",
      "tools" => ["play"]
    }

    writer = environment(ctx, "writer", senses, [model], %{}, tools: [play])
    desk = desk(ctx, @noted)
    to = %{"writer" => %{session: writer, about: "writes"}}
    handoff = start_supervised!({Handoff, to: to, back: desk})

    assert Handoff.overview(handoff) == nil
    {:ok, 1} = Handoff.give(handoff, "writer", "A bass that squeaks.", "squeaky bass")
    report(desk)
    assert "task 1, squeaky bass: completed (writer, " <> _ = Handoff.overview(handoff)
    [_, tasks] = Handoff.tools(handoff, to)
    assert {:ok, all} = tasks.run.(%{})
    assert all == Handoff.overview(handoff)
    assert {:ok, one} = tasks.run.(%{"n" => 1})
    assert one =~ "Asked: A bass that squeaks."
    assert one =~ "- play: done, It squeaks."
    assert one =~ "Report: I kept the squeaky bass."
    assert {:error, "There is no task 7" <> _} = Handoff.look(handoff, 7)
  end

  test "a helper's word is checked: what was refused is told to it once, and then the task has failed", ctx do
    {:ok, calls} = Agent.start_link(fn -> 0 end)

    keep = fn from ->
      run = fn _ ->
        if Agent.get_and_update(calls, &{&1 + 1, &1 + 1}) >= from,
          do: {:ok, "Kept."},
          else: {:error, "slow has to be below fast"}
      end

      %{name: "keep", description: "Keeps it.", parameters: %{"type" => "object"}, for: [:open], run: run}
    end

    writer = fn keep ->
      {gateway, asked} =
        StubGateway.start([{"keep", %{}}, "I kept it.", {"keep", %{"now" => 1}}, "Now it is kept."], Loop)

      senses = %{"tasks" => %{"from" => "post", "types" => %{"task" => %{"data" => plain(text(text: "string"))}}}}

      model = %{
        "level" => "model",
        "gateway" => gateway,
        "model" => "cloud/haiku",
        "private" => false,
        "prompt" => "You write.",
        "tools" => ["keep"]
      }

      {environment(ctx, "writer", senses, [model], %{}, tools: [keep]), asked}
    end

    desk = desk(ctx, @noted)

    give = fn helper, about ->
      to = %{"writer" => Map.put(helper, :about, "writes")}
      handoff = start_supervised!({Handoff, to: to, back: desk}, id: make_ref())
      {:ok, 1} = Handoff.give(handoff, "writer", "A style.", about)
      {report(desk), handoff}
    end

    {mends, asked} = writer.(keep.(2))
    assert {%{"ok" => true, "text" => "Now it is kept."}, _} = give.(%{session: mends}, nil)

    assert Enum.any?(
             Enum.at(asked.(), 2)["messages"],
             &(&1["content"] =~ "keep was refused: slow has to be below fast")
           )

    {never, _} = writer.(keep.(99))
    assert {%{"ok" => false, "text" => "It is not done: keep was refused: " <> _}, h} = give.(%{session: never}, nil)
    assert [%{state: :failed}] = Handoff.tasks(h)

    {says, _} = helper(ctx, ["Done.", "Really done."])

    check = fn
      %{about: "wobble", report: "Really done."} -> :ok
      _ -> {:error, "nothing was kept"}
    end

    assert {%{"ok" => true, "text" => "Really done."}, _} = give.(%{session: says, check: check}, "wobble")
  end

  test "a model hands over with a tool, and is asked again when the report is there", ctx do
    {writer, written} = helper(ctx, [{:slow, "Done: wobble."}])

    {gateway, asked} =
      StubGateway.start(
        [
          {"hand_over", %{"to" => "writer", "about" => "wobble", "task" => "A thing for the drop."}},
          "The writer is on it.",
          "It is there now."
        ],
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

    desk = desk(ctx, [model], Handoff.tools(name, to))
    start_supervised!({Handoff, name: name, to: to, back: desk})

    {:ok, id} = Session.say(desk, "Something that wobbles, please.")
    assert %{reply: "The writer is on it."} = Session.await(desk, id)
    assert %{"text" => "Done: wobble."} = report(desk)

    assert Enum.any?(
             hd(asked.())["tools"],
             &(&1["function"]["name"] == "hand_over" and &1["function"]["description"] =~ "writer: writes pieces")
           )

    # what it is about is said to the helper too
    assert List.last(hd(written.())["messages"])["content"] =~ "wobble: A thing for the drop."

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
