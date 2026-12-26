defmodule Cascode.StartsTest do
  # a skill's step that starts a sub-agent before System 2's model has its first turn, with each kind of backend
  use ExUnit.Case, async: true, parameterize: [%{backend: Cascode.System2.Loop}, %{backend: Cascode.StubBackend}]

  alias Cascode.{JSON, Ledger, Session, StubGateway}
  alias Cascode.System2.Loop
  alias Cascode.Tier.{Skills, System2}

  @moduletag :tmp_dir
  @ask %{"env" => "chat", "text" => "What is the code?"}

  setup %{tmp_dir: tmp} do
    File.mkdir_p!(Path.join(tmp, "files"))
    File.write!(Path.join(tmp, "files/a.txt"), "the code is 7421\n")
    %{path: Path.join(tmp, "ledger.jsonl"), files: Path.join(tmp, "files")}
  end

  # the look-up skill, whose decision says "lookup" of what asks for the code, before System 2 with a reader
  defp tiers(ctx, replies, starts, opts) do
    {gateway, requests} = StubGateway.start(replies, ctx.backend)
    says = fn %{"text" => t} -> if t =~ "code", do: {:ok, "lookup"}, else: :not_sure end
    skills = [dirs: ["test/fixtures/skills/look-up"], implementations: %{"needs-lookup" => [run: says]}, starts: starts]
    reader = [description: "reads files", prompt: "You read.", workspace: ctx.files, tools: ["read"]]
    {own, opts} = Keyword.pop(opts, :reader, [])
    base = [gateway: gateway, model: "m", local: ["m"], backend: {ctx.backend, []}, tools: ["delegate", "file_gap"]]
    system2 = base |> Keyword.merge(delegates: %{"reader" => Keyword.merge(reader, own)}) |> Keyword.merge(opts)
    {[{Skills, skills}, {System2, system2}], requests}
  end

  defp decide(ctx, replies, starts, opts \\ [], input \\ @ask, hooks \\ []) do
    {tiers, requests} = tiers(ctx, replies, starts, opts)
    {:ok, loop} = Cascode.new(ledger_path: ctx.path, tiers: tiers, hooks: hooks)
    {decision, loop} = Cascode.decide(loop, input)
    Cascode.close(loop)
    assert {:ok, _} = Ledger.verify(ctx.path)
    {decision, for(%{"entry" => e} <- Ledger.read(ctx.path), do: e), requests.()}
  end

  defp kind(entries, kind), do: Enum.filter(entries, &(&1["kind"] == kind))
  defp tools(request), do: for(t <- request["tools"], do: t["function"]["name"])
  defp read, do: {"cascode_read", %{"path" => "a.txt"}}
  defp text(request), do: JSON.encode!(request["messages"])

  test "the reader is started with the message, and the model goes on from its report with all its tools", ctx do
    {d, entries, [first, _, talker]} = decide(ctx, [read(), "It is 7421.", "7421."], %{"lookup" => "reader"})
    assert %{"tier" => "system2", "action" => "reply", "by" => %{"text" => "7421.", "steps" => 3, "tokens" => 330}} = d
    start = %{"action" => "lookup", "agent" => "reader"}

    assert [%{"tier" => "skills", "start" => ^start, "asked" => [%{"said" => "lookup"}]}, %{"tier" => "system2"}] =
             d["tried"]

    # the records are those of a call that the model makes
    assert [
             %{"start" => ^start},
             %{"parent" => 1, "agent" => "reader", "task" => "What is the code?", "private" => true}
           ] =
             kind(entries, "run")

    assert [
             %{"step" => "model", "run" => 2},
             %{"tool" => "read", "run" => 2},
             %{"step" => "model", "run" => 2},
             %{"tool" => "delegate", "run" => 1, "ok" => true, "arguments" => %{"agent" => "reader"}},
             %{"step" => "model", "run" => 1}
           ] = kind(entries, "step")

    assert [_, %{"content" => brief}] = first["messages"]
    assert String.replace_prefix(brief, "Task: ", "") == "What is the code?"
    assert text(talker) =~ "Report from reader (run 2):\\nIt is 7421."
    assert for(t <- tools(talker), do: String.replace_prefix(t, "cascode_", "")) == ["delegate", "file_gap"]
  end

  test "with :answer the report is the answer, whole, and the model is not asked", ctx do
    long = String.duplicate("7421 ", 200) <> "end"
    starts = %{"lookup" => {"reader", :answer}}
    {d, entries, requests} = decide(ctx, [long], starts, result_chars: 100)
    assert %{"action" => "reply", "by" => %{"text" => ^long, "run" => 1, "steps" => 1}} = d
    assert [_] = requests
    assert [%{"run" => 2}, %{"run" => 1, "reason" => "done", "messages" => messages}] = kind(entries, "run_end")

    assert [%{"content" => _}, %{"tool_calls" => [_]}, %{"content" => "Report from" <> _}, %{"content" => ^long}] =
             messages

    # an answer that must be one of the actions is the model's to give
    go = ~s({"action": "go", "confidence": 1})
    assert {%{"action" => "go"}, _, [_, _]} = decide(ctx, ["It is 7421.", go], starts, actions: ["go"])
  end

  test "when the reader fails, is refused or is not the run's to call, the model starts as it would have", ctx do
    for start <- ["reader", {"reader", :answer}] do
      starts = %{"lookup" => start}

      untouched = fn {d, entries, requests}, why ->
        assert %{"by" => %{"text" => "I do not know."}} = d
        refute text(List.last(requests)) =~ "reader"

        assert [%{"ok" => false, "result" => result}] =
                 for(%{"step" => "tool"} = e <- entries, e["tool"] == "delegate", do: e)

        assert result =~ why
        File.rm!(ctx.path)
        requests
      end

      # past a cap of its own
      ctx |> decide([read(), "I do not know."], starts, reader: [tokens: 1]) |> untouched.("out of tokens")
      # a guard is asked, as for the model's own call
      no = {"PreToolUse", fn e -> if e["tool"] == "delegate", do: {:block, "not now"}, else: :ok end}
      assert [_] = ctx |> decide(["I do not know."], starts, [], @ask, [no]) |> untouched.("not now")
      # a run without the tool
      assert [_] = ctx |> decide(["I do not know."], starts, tools: ["file_gap"]) |> untouched.("delegate")
      assert [_] = ctx |> decide(["I do not know."], %{"lookup" => "nobody"}) |> untouched.("No agent named")
    end
  end

  test "a private message does not go to one that sends, and an open one gets nothing private", ctx do
    search = %{name: "search", description: "", parameters: %{}, example: %{}, sends: true, for: [:private, :open]}
    search = Map.put(search, :run, fn _ -> {:ok, "found"} end)
    opts = [reader: [workspace: nil, tools: ["search"], catalog: [search]]]
    starts = %{"lookup" => "reader"}
    {_, entries, [_]} = decide(ctx, ["No."], starts, opts)

    assert [%{"tool" => "delegate", "ok" => false, "result" => "it was not started" <> _}] =
             Enum.filter(kind(entries, "step"), &(&1["tool"] == "delegate"))

    File.rm!(ctx.path)
    {_, entries, [_, _]} = decide(ctx, ["Found.", "Yes."], starts, opts, Map.put(@ask, "private", false))
    assert [_, %{"parent" => 1, "private" => false}] = kind(entries, "run")

    # the files are not open: the reader of an open message has no `read`
    File.rm!(ctx.path)
    {_, entries, _} = decide(ctx, [read(), "None.", "No."], starts, [], Map.put(@ask, "private", false))
    refute JSON.encode!(entries) =~ "the code is 7421"
  end

  test "one that works in place goes on from the conversation, and so does the next message", ctx do
    ctx = %{ctx | backend: Loop}
    input = %{"text" => "The code?", "env" => "chat"}
    use_read = {"use_tool", %{"name" => "read", "arguments" => %{"path" => "a.txt"}}}
    opts = [reader: [in_place: true]]

    {one, _, [first, second, talker]} =
      decide(ctx, [use_read, "It is 7421.", "7421."], %{"lookup" => "reader"}, opts, input)

    assert [%{"role" => "system"}, %{"role" => "user"} = task, %{"tool_calls" => [call]}, %{"content" => told}] =
             first["messages"]

    assert told =~ "Your brief: The code?"
    assert text(second) =~ "the code is 7421"
    assert first["tools"] == talker["tools"]

    # the talker has the conversation, the call and the report, and nothing of the reader's own
    assert [_, ^task, %{"tool_calls" => [same]}, %{"role" => "tool", "content" => "Report from reader" <> _}] =
             talker["messages"]

    assert same["function"] == call["function"]

    next = %{"text" => "Sure?", "earlier" => [one["seq"]]}
    {_, _, [request]} = decide(ctx, ["Yes."], %{}, opts, next)
    assert List.starts_with?(request["messages"], talker["messages"])
  end

  test "in a session a message and another source's event both start it, and it can be interrupted", ctx do
    {tiers, _} = tiers(ctx, ["It is 7421.", "7421.", "It is 7421.", "7421.", :hang], %{"lookup" => "reader"}, [])
    {:ok, session} = Session.start_link(loop: [ledger_path: ctx.path, tiers: tiers], input: %{"env" => "chat"})
    {:ok, id} = Session.say(session, "The code?")
    assert %{reply: "7421.", steps: [%{kind: :agent, name: "reader", state: :done}, _, _]} = Session.await(session, id)

    # its quick lane passes it on with what is to be started
    {:ok, id} = Session.event(session, %{"type" => "ask", "source" => "test", "text" => "The code?"})
    assert %{reply: "7421.", steps: [%{kind: :agent, name: "reader"} | _]} = Session.await(session, id)

    Session.subscribe(session)
    {:ok, id} = Session.say(session, "The code again?")
    assert_receive {Session, _, {:turn, %{id: ^id, steps: [%{kind: :agent}]}}}, 10_000
    Session.interrupt(session)
    assert %{state: :interrupted} = Session.await(session, id)
  end

  test "an action that starts nothing is the decision, and what cannot be a start is refused", ctx do
    assert {%{"tier" => "skills", "action" => "lookup"}, _, []} = decide(ctx, ["x"], %{})

    assert {%{"tier" => "system2", "tried" => [skills, _]}, _, [_]} =
             decide(ctx, ["A poem."], %{"lookup" => "reader"}, [], %{@ask | "text" => "Write a poem"})

    refute is_map_key(skills, "start")
    assert_raise ArgumentError, ~r/:starts is/, fn -> decide(ctx, [], %{"lookup" => {"reader", :maybe}}) end
  end
end
