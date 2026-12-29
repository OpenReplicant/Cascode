defmodule Cascode.System2Test do
  # the System 2 tier against a scripted model on 127.0.0.1, with each kind of backend: the loop in Elixir, and a scripted
  # agent over ACP, which a test that gives a `mode` always uses
  use ExUnit.Case, async: true, parameterize: [%{backend: Cascode.System2.Loop}, %{backend: Cascode.StubBackend}]

  alias Cascode.{HTTP, JSON, Ledger, StubBackend, StubGateway}
  alias Cascode.System2.{Graphboard, Keep, Loop, OpenCode}
  alias Cascode.Tier.{ExactCache, System2}

  setup do
    dir = Path.join(System.tmp_dir!(), "system2-#{System.unique_integer([:positive])}")
    File.mkdir_p!(Path.join(dir, "files"))
    File.write!(Path.join(dir, "files/a.txt"), "the code is 7421\n")
    on_exit(fn -> File.rm_rf!(dir) end)
    %{dir: dir, files: Path.join(dir, "files"), path: Path.join(dir, "ledger.jsonl")}
  end

  # decides one input with the given model replies; returns the decision, the ledger's entries and the requests
  defp decide(ctx, replies, opts, input \\ %{"text" => "What is the code in a.txt?"}, hooks \\ []) do
    {gateway, requests} = StubGateway.start(replies, ctx.backend)
    {mode, opts} = Keyword.pop(opts, :mode)
    backend = if mode, do: {StubBackend, mode: mode}, else: {ctx.backend, []}

    base = [
      gateway: gateway,
      model: "m",
      api_key: "gateway-key",
      private_key: "local-key",
      local: ["m"],
      workspace: ctx.files,
      backend: backend
    ]

    tiers = [{ExactCache, []}, {System2, Keyword.merge(base, opts)}]
    {:ok, loop} = Cascode.new(ledger_path: ctx.path, tiers: tiers, hooks: hooks)
    {decision, loop} = Cascode.decide(loop, input)
    Cascode.close(loop)
    assert {:ok, _} = Ledger.verify(ctx.path)
    {decision, Ledger.read(ctx.path), requests.()}
  end

  defp entries(lines, kind), do: for(%{"entry" => %{"kind" => ^kind} = e} <- lines, do: e)
  defp steps(lines, step), do: for(%{"step" => ^step} = e <- entries(lines, "step"), do: e)
  defp last(request), do: List.last(request["messages"])["content"]
  defp result(request), do: Enum.find_value(Enum.reverse(request["messages"]), &(&1["role"] == "tool" && &1["content"]))

  test "a task is finished with its steps, and its answer as a candidate, in the ledger", ctx do
    replies = [{"cascode_read", %{"path" => "a.txt"}}, "The code is 7421."]
    {decision, lines, [first, second]} = decide(ctx, replies, [])

    assert %{"tier" => "system2", "action" => "reply", "confidence" => nil} = decision
    assert %{"text" => "The code is 7421.", "run" => 1, "model" => "m", "steps" => 2, "tokens" => 220} = decision["by"]
    assert %{"cost" => nil, "ms" => ms} = decision["by"]
    assert is_integer(ms)
    kinds = for %{"entry" => e} <- lines, do: e["step"] || e["kind"]
    assert kinds == ~w(run model tool model run_end candidate decision)

    assert [%{"tool" => "read", "ok" => true, "result" => "the code is 7421\n", "run" => 1}] = steps(lines, "tool")
    assert [%{"reasoning" => "let me think", "tool_calls" => [%{"name" => name}]}, _] = steps(lines, "model")
    assert name == if(ctx.backend == Loop, do: "read", else: "cascode_read")
    assert [%{"reason" => "done", "steps" => 2, "tokens" => 220}] = entries(lines, "run_end")
    assert [%{"answer" => %{"action" => "reply", "text" => "The code is 7421."}}] = entries(lines, "candidate")

    # the gateway gets its own key, the loop's prompt and the model's name; the ledger gets no key
    assert first["key"] == "Bearer local-key"
    assert first["model"] == "m"
    assert [%{"role" => "system", "content" => "You finish one task" <> _}, %{"role" => "user"}] = first["messages"]
    refute File.read!(ctx.path) =~ "-key"

    # the next request starts as the first did, its past reasoning gone and the result pointing to the ledger
    assert Enum.take(second["messages"], 2) == first["messages"]
    assert second["tools"] == first["tools"]
    refute JSON.encode!(second["messages"]) =~ "let me think"
    assert result(second) == "the code is 7421\n\n[ledger 3]"
    refute JSON.encode!(second["messages"]) =~ "Scratchpad"
  end

  test "a tool's step comes after the reply that called it, even when the reply is still open", ctx do
    ctx = %{ctx | backend: StubBackend}
    {_, lines, _} = decide(ctx, [{:slow, {"cascode_read", %{"path" => "a.txt"}}}, "Done."], mode: "eager")
    assert for(%{"entry" => %{"step" => s}} <- lines, do: s) == ~w(model tool model)
  end

  test "a candidate teaches nothing until someone does", ctx do
    {_, _, _} = decide(ctx, ["Done."], [])
    {:ok, loop} = Cascode.new(ledger_path: ctx.path, tiers: [{ExactCache, []}])
    assert {%{"tier" => "abstain"}, _} = Cascode.decide(loop, %{"text" => "What is the code in a.txt?"})
  end

  test "what day it is goes after the task when that is asked for", ctx do
    {_, _, [request]} = decide(ctx, ["Yes."], [today: true], %{"text" => "Is it late?"})
    text = List.last(request["messages"])["content"]
    assert [_, day] = Regex.run(~r/Is it late\?\n\n\[It is [A-Z][a-z]+day, (\d{4}-\d\d-\d\d), \d\d:\d\d\]\z/, text)
    assert abs(Date.diff(Date.from_iso8601!(day), NaiveDateTime.to_date(NaiveDateTime.local_now()))) <= 1
    {_, _, [request]} = decide(ctx, ["Yes."], [], %{"text" => "Is it late?"})
    refute JSON.encode!(request["messages"]) =~ "[It is"
  end

  test "with actions, the answer is one of them or the tier abstains", ctx do
    said = ~s|It is a refund.\n{"action": "refund", "confidence": 0.8}|
    {decision, _, [request]} = decide(ctx, [said], actions: ["refund", "ship"])
    assert %{"action" => "refund", "confidence" => 0.8} = decision
    # whoever reads it is not shown the line
    assert decision["by"]["text"] == "It is a refund."
    assert hd(request["messages"])["content"] =~ "one of: refund, ship"

    {decision, lines, _} = decide(ctx, [~s|{"action": "delete", "confidence": 1}|], actions: ["refund", "ship"])
    assert %{"tier" => "abstain", "action" => nil, "by" => %{"reason" => "its answer names no listed" <> _}} = decision
    assert decision["by"]["text"] =~ "delete"
    assert length(entries(lines, "candidate")) == 1
  end

  test "the caps on steps, tokens and time end a run", ctx do
    again = {"cascode_read", %{"path" => "a.txt"}}

    {decision, lines, requests} = decide(ctx, [again], steps: 3)
    assert decision["tier"] == "abstain"
    assert length(requests) == 3
    assert List.last(requests)["tool_choice"] == "none"
    assert last(List.last(requests)) =~ "last turn"
    assert List.last(entries(lines, "run_end"))["reason"] =~ "out of steps"
    assert %{"run" => 1, "reason" => "out of steps" <> _, "steps" => 3, "tokens" => 330} = decision["by"]

    {_, lines, requests} = decide(ctx, [again], tokens: 200)
    assert length(requests) == 2
    assert List.last(requests)["max_tokens"] == 90
    assert List.last(entries(lines, "run_end"))["reason"] =~ "out of tokens"

    {_, lines, _} = decide(ctx, [:hang], time: 1500)
    assert %{"reason" => "out of time" <> _, "ms" => ms} = List.last(entries(lines, "run_end"))
    assert ms < 5000
  end

  test "a backend that hangs, exits or speaks another version abstains, and leaves nothing behind", ctx do
    for {mode, why, opts} <- [
          {"hang", "out of time", [time: 1500]},
          {"exit", "exited with status 3", []},
          {"future", "speaks ACP 2", []}
        ] do
      {decision, lines, _} = decide(ctx, ["Done."], [mode: mode, folder: ctx.dir] ++ opts)
      assert decision["tier"] == "abstain"
      assert List.last(entries(lines, "run_end"))["reason"] =~ why
    end

    assert Path.wildcard(Path.join(ctx.dir, "cascode-*")) == []
  end

  @tag :capture_log
  test "a missing program is a recorded failure, not a crash of the loop", ctx do
    {decision, lines, _} = decide(ctx, ["Done."], backend: {OpenCode, cmd: "/no/such/opencode"})
    assert decision["tier"] == "abstain"
    assert List.last(entries(lines, "run_end"))["reason"] =~ "no such program"
    assert decision["by"]["reason"] =~ "no such program"
  end

  test "lines that are not messages are passed over, and a permission is refused", ctx do
    assert {%{"action" => "reply"}, _, _} = decide(ctx, ["Done."], mode: "noise")
    {decision, lines, _} = decide(ctx, ["Done."], mode: "permission")
    assert decision["action"] == "reply"
    assert [%{"answer" => "refused", "asked" => %{"title" => "bash"}}] = steps(lines, "permission")
  end

  test "a gateway error is a step in the ledger", ctx do
    {decision, lines, _} = decide(ctx, [{:status, 500}], [])
    assert decision["tier"] == "abstain"
    assert [%{"error" => "500 no"}] = steps(lines, "model")
  end

  test "other tools are two steps away, and a guess is told the step", ctx do
    fetch = %{
      name: "web_fetch",
      description: "Fetch a web page and return its text",
      parameters: %{"type" => "object"},
      example: %{"url" => "http://example.org"},
      for: [:private],
      run: fn %{"url" => url} -> {:ok, "page of " <> url} end
    }

    use_it = {"cascode_use_tool", %{"name" => "web_fetch", "arguments" => %{"url" => "u"}}}

    replies = [
      {"web_search", %{"q" => "x"}},
      use_it,
      {"cascode_find_tools", %{"query" => "get a page from the web"}},
      use_it,
      use_it,
      "Done."
    ]

    {_, lines, requests} = decide(ctx, replies, catalog: [fetch])
    [_, guessed, unloaded, found, used, expired] = Enum.map(requests, &result/1)

    assert guessed =~ ~s|web_search is not loaded. Call find_tools with {"query": "web search"}|
    assert unloaded =~ ~s|web_fetch is not loaded. Call find_tools|
    assert found =~ ~s|Example: use_tool {"arguments":{"url":"http://example.org"},"name":"web_fetch"}|
    assert used =~ "page of u"
    assert expired =~ "web_fetch is not loaded"

    # a tool that a program refused by itself is in the ledger too
    refused = if ctx.backend == Loop, do: "tool", else: "backend_tool"
    assert %{"tool" => "web_search", "ok" => false} = hd(steps(lines, refused))
    # loading changed nothing the model server has cached
    assert requests |> Enum.map(& &1["tools"]) |> Enum.uniq() |> length() == 1
  end

  test "read stays in the workspace", ctx do
    File.write!(Path.join(ctx.files, ".env"), "SECRET=1")
    File.ln_s!("/etc", Path.join(ctx.files, "link"))
    paths = ["../ledger.jsonl", "/etc/hostname", "link/hostname", ".env", "none.txt"]
    {_, lines, _} = decide(ctx, for(p <- paths, do: {"cascode_read", %{"path" => p}}) ++ ["Done."], [])
    refused = steps(lines, "tool")
    assert length(refused) == 5
    assert Enum.all?(refused, &(&1["ok"] == false))
    refute JSON.encode!(refused) =~ "SECRET"
  end

  test "read finds the lines that hold a text, only in what it may read", ctx do
    File.mkdir_p!(Path.join(ctx.files, "docs/deep"))
    File.write!(Path.join(ctx.files, "docs/a.md"), "one\nThe Port is 8090\n")
    File.write!(Path.join(ctx.files, "docs/deep/b.md"), "port " <> String.duplicate("x", 2000))
    File.write!(Path.join(ctx.files, "docs/.env"), "PORT=1")
    File.write!(Path.join(ctx.files, "docs/port.txt"), "")
    File.write!(Path.join(ctx.files, "docs/image"), <<255, "port">>)
    File.write!(Path.join(ctx.files, "many.txt"), String.duplicate("same\n", 50))
    File.ln_s!("/etc", Path.join(ctx.files, "docs/link"))
    ask = fn path, text -> {"cascode_read", %{"path" => path, "find" => text}} end

    replies = [
      ask.("docs", "port"),
      ask.("docs/a.md", "PORT"),
      ask.("many.txt", "same"),
      ask.(".", "zebra"),
      ask.("no", "x"),
      {"cascode_read", %{"find" => "8090"}}
    ]

    {_, lines, _} = decide(ctx, replies ++ ["Done."], [])
    [folder, file, many, none, missing, anywhere] = steps(lines, "tool")

    assert ["docs/port.txt (by its name)", "docs/a.md-1- one", "docs/a.md:2: The Port is 8090" | long] =
             String.split(folder["result"], "\n")

    assert ["docs/deep/b.md:1: port" <> _ | _] = long
    assert Enum.all?(long, &(String.length(&1) < 720))
    assert file["result"] == "docs/a.md-1- one\ndocs/a.md:2: The Port is 8090"
    assert many["result"] =~ ~r/many\.txt:1: same.*more lines hold some of it/s
    assert length(String.split(many["result"], "\n")) < 45
    assert none["result"] == "Nothing in . holds it."
    assert %{"ok" => false, "result" => "There is no file no."} = missing
    assert anywhere["result"] =~ "docs/a.md:2: The Port is 8090"
  end

  test "a long file comes in pages of whole lines", ctx do
    File.write!(
      Path.join(ctx.files, "long.txt"),
      Enum.map_join(1..100, "\n", &"line #{&1} #{String.duplicate("x", 20)}")
    )

    ask = fn start -> {"cascode_read", %{"path" => "long.txt", "start" => start}} end
    {_, lines, _} = decide(ctx, [ask.(1), ask.(31), ask.(95), ask.(101), "Done."], result_chars: 1000)
    [first, second, last, past] = for s <- steps(lines, "tool"), do: String.split(s["result"], "\n")
    assert "(lines 1 to " <> rest = hd(first)
    {stop, " of 100; for more, start at " <> next} = Integer.parse(rest)
    assert next == "#{stop + 1})"
    assert length(first) == stop + 1 and List.last(first) =~ "line #{stop} "
    assert Enum.at(second, 1) =~ "line 31 "
    assert ["(lines 95 to 100, the last)", "line 95 " <> _ | _] = last
    assert past == ["(the file has only 100 lines)"]
  end

  test "a tool that is named and has nothing behind it stops the start" do
    opts = [gateway: "http://127.0.0.1:1/v1", model: "m", tools: ["ledger", "find_tools", "recall"]]

    assert_raise ArgumentError, "the run needs tools with nothing behind them: find_tools, recall", fn ->
      System2.init(opts, [])
    end

    helper = [delegates: %{"helper" => [tools: ["read"]]}]

    assert_raise ArgumentError, ~r/them: read$/, fn ->
      System2.init(Keyword.merge(opts, [tools: ["delegate"]] ++ helper), [])
    end

    assert {:ok, _} = System2.init(Keyword.merge(opts, tools: ["read", "ledger"], workspace: "."), [])
  end

  test "a long result is cut, and its full text comes from the ledger", ctx do
    File.write!(Path.join(ctx.files, "long.txt"), String.duplicate("x", 5000) <> "THE END" <> <<255>>)

    replies = [
      {"cascode_read", %{"path" => "long.txt"}},
      {"cascode_ledger", %{"seq" => 3, "from" => 5000}},
      "Done."
    ]

    {_, _, [_, cut, rest]} = decide(ctx, replies, result_chars: 1000)
    assert result(cut) =~ "[characters 0 to 1000 of 5008]\n[ledger 3]"
    assert result(rest) =~ "THE END\uFFFD"
  end

  test "the ledger tool shows outcomes and what was taught only when the option is on", ctx do
    {:ok, loop} = Cascode.new(ledger_path: ctx.path, tiers: [])
    {_, loop} = Cascode.decide(loop, %{"order" => "apples"})
    {:ok, loop} = Cascode.outcome(loop, 1, %{"reward" => 1})
    {:ok, loop} = Cascode.teach(loop, %{"order" => "pears"}, %{"action" => "ship", "confidence" => 1}, "person")
    Cascode.close(loop)
    asks = [%{"words" => "apples"}, %{"seq" => 2}, %{"seq" => 3}]
    {_, _, requests} = decide(ctx, for(a <- asks, do: {"cascode_ledger", a}) ++ ["Done."], [])
    [_, found, outcome, taught] = Enum.map(requests, &result/1)
    assert found =~ "apples"
    assert outcome =~ "No entry 2"
    assert taught =~ "No entry 3"

    asks = [%{"words" => "apples"}, %{"words" => "pears"}]
    {_, _, requests} = decide(ctx, for(a <- asks, do: {"cascode_ledger", a}) ++ ["Done."], outcomes: true)
    [_, found, taught] = Enum.map(requests, &result/1)
    assert found =~ ~s|outcome: {"reward":1}|
    assert taught =~ ~s|"action":"ship"|
  end

  test "of several outcomes the ledger tool shows a person's before any other, and the session's own last", ctx do
    {:ok, loop} = Cascode.new(ledger_path: ctx.path, tiers: [])
    session = %{"source" => "session", "ended" => "abstained"}
    env = %{"source" => "env", "result" => "bad"}
    person = %{"source" => "person", "result" => "good"}
    # from before an outcome had to name its source: a person's
    unnamed = %{"result" => "good"}

    loop =
      for {order, outcomes} <- [
            {"apples", [person, env, session]},
            {"pears", [env, session]},
            {"plums", [unnamed, env]}
          ],
          reduce: loop do
        loop ->
          {%{"seq" => seq}, loop} = Cascode.decide(loop, %{"order" => order})
          Enum.reduce(outcomes, loop, fn o, loop -> elem(Cascode.outcome(loop, seq, o), 1) end)
      end

    Cascode.close(loop)
    asks = for order <- ["apples", "pears", "plums"], do: {"cascode_ledger", %{"words" => order}}
    {_, _, requests} = decide(ctx, asks ++ ["Done."], outcomes: true)
    [_, apples, pears, plums] = Enum.map(requests, &result/1)
    assert apples =~ ~s|outcome: {"result":"good","source":"person"}|
    assert pears =~ ~s|outcome: {"result":"bad","source":"env"}|
    assert plums =~ ~s|outcome: {"result":"good"}|
  end

  test "a gap is filed, and bad arguments and unknown tools get an answer", ctx do
    replies = [
      {"cascode_file_gap", %{"gap" => "cannot send mail"}},
      {"cascode_read", %{}},
      {"cascode_nope", %{}},
      "Done."
    ]

    {_, lines, requests} = decide(ctx, replies, [])
    assert [%{"gap" => "cannot send mail", "run" => 1}] = entries(lines, "gap")
    assert result(Enum.at(requests, 2)) =~ "read cannot take {}"
    assert result(Enum.at(requests, 3)) =~ "nope is not a tool here"
  end

  test "a sub-agent works in a run of its own and reports back", ctx do
    replies = [
      {"cascode_delegate", %{"agent" => "reader", "brief" => "Read a.txt and report the code."}},
      {"cascode_read", %{"path" => "a.txt"}},
      "7421",
      "The code is 7421."
    ]

    reader = [description: "reads files", workspace: ctx.files, steps: 5]
    {decision, lines, requests} = decide(ctx, replies, delegates: %{"reader" => reader}, workspace: nil)
    assert decision["by"]["text"] == "The code is 7421."
    assert [%{"input" => _}, %{"agent" => "reader", "parent" => 1, "task" => "Read a.txt" <> _}] = entries(lines, "run")
    assert [%{"tool" => "read", "run" => 3}, %{"tool" => "delegate", "run" => 1}] = steps(lines, "tool")
    assert result(List.last(requests)) =~ "Report from reader (run 3):\n7421"
    # it saw only its brief
    assert [_, %{"content" => brief}] = Enum.at(requests, 1)["messages"]
    assert String.replace_prefix(brief, "Task: ", "") == "Read a.txt and report the code."
  end

  test "a sub-agent in place goes on from the conversation, and only its report stays", ctx do
    ctx = %{ctx | backend: Loop}

    replies = [
      {"delegate", %{"agent" => "reader", "brief" => "Find the code."}},
      {"use_tool", %{"name" => "read", "arguments" => %{"path" => "a.txt"}}},
      {"delegate", %{"agent" => "reader", "brief" => "again"}},
      "It is 7421.",
      "The code is 7421."
    ]

    reader = [description: "reads files", in_place: true, prompt: "You read.", workspace: ctx.files, tools: ["read"]]
    input = %{"text" => "And the code?", "earlier" => [%{"text" => "hi", "reply" => "Hello."}]}
    opts = [delegates: %{"reader" => reader}, workspace: nil, tools: ["delegate"], request: %{"temperature" => 0}]
    {decision, lines, requests} = decide(ctx, replies, opts, input)
    assert decision["by"]["text"] == "The code is 7421."

    [first, second, third, _, last] = requests
    # the conversation is one, and the tools of the sub-agent are not in the list
    assert [%{"role" => "system"}, %{"content" => "hi"}, %{"content" => "Hello."}, %{"content" => "And the code?"}] =
             first["messages"]

    assert ["delegate", "use_tool"] = for(t <- first["tools"], do: t["function"]["name"])
    same = &Map.take(&1, ["tools", "model", "temperature"])
    assert Enum.all?(requests, &(same.(&1) == same.(first)))

    # each request starts as the one before it ended, so the server has read it
    assert List.starts_with?(second["messages"], first["messages"])
    assert [%{"role" => "assistant"}, %{"role" => "tool", "content" => told}] = Enum.drop(second["messages"], 4)
    assert told =~ ~r/sub-agent.*You read\..*- read: .*"path".*Your brief: Find the code\.\n\nBegin now/s
    assert List.starts_with?(third["messages"], second["messages"])
    assert result(third) =~ "the code is 7421"

    # afterwards only the call and the report are there
    # (an id is not in the text that a model reads)
    calls = &for(%{"tool_calls" => [c]} <- &1["messages"], do: c["function"])
    assert Enum.take(last["messages"], 4) == first["messages"]
    assert calls.(last) == Enum.take(calls.(second), 1)
    assert [%{"role" => "tool", "content" => "Report from reader (run" <> report}] = Enum.drop(last["messages"], 5)
    assert report =~ "It is 7421."
    refute JSON.encode!(last["messages"]) =~ "the code is 7421\\n"

    assert [_, %{"agent" => "reader", "in_place" => true, "task" => "Find the code."}] = entries(lines, "run")
    # a sub-agent has only its own tools
    assert [%{"tool" => "read", "ok" => true}, %{"tool" => "delegate", "ok" => false} | _] = steps(lines, "tool")
  end

  test "a sub-agent that only calls what is not its own is ended, and what called it hears why", ctx do
    ctx = %{ctx | backend: Loop}
    again = {"delegate", %{"agent" => "reader", "brief" => "Find the code."}}
    reader = [description: "reads files", in_place: true, prompt: "You read.", workspace: ctx.files, tools: ["read"]]
    opts = [delegates: %{"reader" => reader}, workspace: nil, tools: ["delegate"]]

    {decision, lines, requests} =
      decide(ctx, [again, again, again, again, "I could not look it up."], opts, %{"text" => "?"})

    assert decision["by"]["text"] == "I could not look it up."
    assert length(requests) == 5
    assert Enum.map(steps(lines, "tool"), & &1["ok"]) == [false, false, false, false]
    assert result(List.last(requests)) =~ "reader did not finish"
    assert result(List.last(requests)) =~ "not its own, 3 times in a row"

    File.rm!(ctx.path)
    opts = put_in(opts, [:delegates, "reader"], [strays: 1] ++ reader)
    {_, _, requests} = decide(ctx, [again, again, "I could not look it up."], opts, %{"text" => "?"})
    assert result(List.last(requests)) =~ "not its own, 1 times in a row"

    # one in between that is its own starts the count again
    own = {"use_tool", %{"name" => "read", "arguments" => %{"path" => "a.txt"}}}

    {_, _, requests} =
      decide(ctx, [again, again, again, own, again, again, "It is 7421.", "7421."], opts, %{"text" => "?"})

    assert result(List.last(requests)) =~ "It is 7421."
  end

  test "a message goes on from what the model did for the one before it, not only from what it said", ctx do
    ctx = %{ctx | backend: Loop}
    opts = [remind: fn _ -> {:ok, "tea at four"} end]
    call = {"read", %{"path" => "a.txt"}}
    {one, lines, [_, before]} = decide(ctx, [call, "It is 7421."], opts, %{"text" => "The code?", "private" => true})
    assert [%{"messages" => [_, _, _, _]}] = entries(lines, "run_end")

    next = %{"text" => "Sure?", "earlier" => [one["seq"]], "private" => true}
    {_, _, [request]} = decide(ctx, ["Yes."], opts, next)
    assert List.starts_with?(request["messages"], before["messages"])

    assert [%{"role" => "assistant", "content" => "It is 7421."}, %{"role" => "user", "content" => "Sure?" <> _}] =
             Enum.drop(request["messages"], length(before["messages"]))

    # a number that is not a decision's is nothing, and what was private goes no further than a private run
    said = %{"text" => "The code?", "reply" => "It is 7421."}

    for {e, private, n} <- [{said, true, 2}, {said, false, 2}, {999, true, 0}, {1, true, 0}, {one["seq"], false, 0}] do
      {_, _, [request]} = decide(ctx, ["Yes."], [], %{"text" => "Sure?", "earlier" => [e], "private" => private})
      assert [_ | rest] = request["messages"]
      assert length(rest) == n + 1
    end
  end

  test "how much it thinks may differ by the kind of step, and nothing is sent unless it is asked for", ctx do
    call = {"cascode_read", %{"path" => "a.txt"}}
    limits = fn requests -> for r <- requests, do: r["thinking_budget_tokens"] end
    think = [think_tokens: [first: 60, tools: 0, last: 200], think_models: ["m"]]

    {_, _, requests} = decide(ctx, [call, call, "7421."], [steps: 3] ++ think)
    assert limits.(requests) == [60, 0, 200]
    assert for(r <- requests, do: r["passes"]) == ["true", "true", "true"]

    # one that is not named has none, the last is only the last, and one number is for all
    {_, _, requests} = decide(ctx, [call, call, "7421."], steps: 3, think_tokens: %{"tools" => 5}, think_models: ["m"])
    assert limits.(requests) == [nil, 5, nil]
    assert for(r <- requests, do: r["passes"]) == [nil, "true", nil]
    {_, _, requests} = decide(ctx, [call, "7421."], think_tokens: 0, think_models: ["m"])
    assert limits.(requests) == [0, 0]

    # without one, or for a model that is not said to take it, also one that would only stand in, the request is as it was
    for opts <- [
          [],
          [think_tokens: 5, think_models: ["other"]],
          [
            think_tokens: 5,
            think_models: ["m"],
            request: %{"fallbacks" => ["m", "x/y"]},
            private_key: "k",
            local: ["m", "x"]
          ]
        ] do
      {_, _, [request]} = decide(ctx, ["7421."], opts)
      refute is_map_key(request, "thinking_budget_tokens")
      assert request["passes"] == nil
    end

    for {bad, why} <- [
          {[think_tokens: 5], ~r/needs :think_models/},
          {[think_tokens: -1, think_models: ["m"]], ~r/a whole number/},
          {[think_tokens: [then: 1], think_models: ["m"]], ~r/first, tools, last/},
          {[think_tokens: "low", think_models: ["m"]], ~r/a whole number/},
          {[think_models: "m"], ~r/a list/}
        ],
        do: assert_raise(ArgumentError, why, fn -> decide(ctx, ["x"], bad) end)
  end

  test "a sub-agent in place may think more or less, and the prompt goes on as it was", ctx do
    ctx = %{ctx | backend: Loop}
    reader = [description: "reads", in_place: true, prompt: "You read.", workspace: ctx.files, tools: ["read"]]
    use_read = {"use_tool", %{"name" => "read", "arguments" => %{"path" => "a.txt"}}}
    replies = [{"delegate", %{"agent" => "reader", "brief" => "Find the code."}}, use_read, "It is 7421.", "7421."]

    asked = fn own, opts ->
      opts = [delegates: %{"reader" => reader ++ own}, workspace: nil, tools: ["delegate"]] ++ opts
      {_, _, requests} = decide(ctx, replies, [request: %{"reasoning_effort" => "low"}] ++ opts)
      requests
    end

    plain = asked.([], [])
    limited = asked.([think_tokens: [first: 7, tools: 0]], think_tokens: 60, think_models: ["m"])
    assert for(r <- limited, do: r["thinking_budget_tokens"]) == [60, 7, 0, 60]

    # what the server reads is the same with a limit as without
    told = fn requests -> for r <- requests, do: Map.take(r, ~w(tools model reasoning_effort)) end
    assert told.(limited) == told.(plain)
    [first, second, third | _] = for r <- limited, do: r["messages"]
    assert List.starts_with?(second, first) and List.starts_with?(third, second)
  end

  test "a sub-agent in place has the run's model, and nothing that sends", ctx do
    start = fn own, opts ->
      decide(%{ctx | backend: Loop}, ["x"], [delegates: %{"d" => [in_place: true] ++ own}] ++ opts)
    end

    for own <- [[model: "m2"], [class: "c"], [request: %{}]],
        do: assert_raise(ArgumentError, ~r/has the model and :request/, fn -> start.(own, []) end)

    tool = %{name: "t", description: "", parameters: %{}, example: %{}, for: [:private], run: & &1, sends: true}
    assert_raise ArgumentError, ~r/may have no/, fn -> start.([catalog: [tool]], []) end
    assert_raise ArgumentError, ~r/own loop/, fn -> start.([], backend: {OpenCode, []}) end

    # called outside one, its tool says what to do
    {_, lines, _} =
      decide(%{ctx | backend: Loop}, [{"use_tool", %{"name" => "read"}}, "x"], delegates: %{"d" => [in_place: true]})

    assert [%{"ok" => false, "result" => "No sub-agent is at work" <> _}] = steps(lines, "tool")
  end

  test "an input to decide on stays one message, with what came before it", ctx do
    input = %{"text" => "yes", "earlier" => [%{"text" => "ship it?", "reply" => "Shall I?"}]}
    {_, _, [first]} = decide(ctx, [~s({"action": "go", "confidence": 1})], [actions: ["go"]], input)
    assert [%{"role" => "system"}, %{"role" => "user", "content" => content}] = first["messages"]
    assert String.replace_prefix(content, "Task: ", "") =~ ~r/^{/
  end

  test "skills are listed by description and read like files", ctx do
    replies = [{"cascode_read", %{"path" => "skills/brief/SKILL.md"}}, "Done."]
    {_, _, [first, second]} = decide(ctx, replies, skills: "priv/skills")
    assert hd(first["messages"])["content"] =~ "- skills/brief/SKILL.md: Write the brief a sub-agent starts from."
    assert result(second) =~ "# Brief"
  end

  test "what memory holds on a message goes with it, as a step of the run, and nothing does when it holds nothing",
       ctx do
    test = self()
    remind = fn said -> fn query -> send(test, {:asked, query}) && said end end
    ctx = %{ctx | backend: Loop}
    input = %{"text" => "Which port?", "earlier" => "hello"}

    {_, lines, [first]} = decide(ctx, ["8110."], [remind: remind.({:ok, "The port is 8110."})], input)
    assert_received {:asked, "Which port?"}
    assert [%{"role" => "system"} = system, %{"role" => "user", "content" => task}] = first["messages"]
    refute system["content"] =~ "8110"
    assert task =~ ~r/hello.*From memory.*\nThe port is 8110\.\n\[ledger \d+\]\z/s
    # the model has no tool of that name from it
    refute "recall" in for(t <- first["tools"], do: t["function"]["name"])
    assert [%{"tool" => "remind", "result" => "The port is 8110."}, %{"step" => "model"}] = entries(lines, "step")

    for said <- [{:ok, ""}, {:error, "Memory did not answer"}] do
      File.rm!(ctx.path)
      {decision, _, [first]} = decide(ctx, ["Done."], [remind: remind.(said)], %{"text" => "x"})
      assert decision["by"]["text"] == "Done."
      assert List.last(first["messages"])["content"] == "x"
    end

    # a task that is not private gets nothing from memory, unless memory is open
    File.rm!(ctx.path)
    opts = [remind: remind.({:ok, "a secret"}), local: ["local-llm"]]
    {_, _, [first]} = decide(ctx, ["Done."], opts, %{"text" => "x", "private" => false})
    assert List.last(first["messages"])["content"] == "x"

    assert_raise ArgumentError, ~r/:remind needs/, fn ->
      decide(%{ctx | backend: OpenCode}, [], remind: remind.({:ok, ""}))
    end
  end

  test "answers are remembered once the loop is idle, less those said to be bad, and again when that failed", ctx do
    test = self()
    {:ok, down} = Agent.start_link(fn -> 1 end)

    take = fn turns ->
      failing = Agent.get_and_update(down, &{&1 > 0, &1 - 1})
      send(test, {:sent, failing, Enum.map_join(turns, "\n\n", & &1.text)})
      if failing, do: {:error, "down"}, else: {:ok, turns}
    end

    hooks = Keep.hooks([idle: 100, person: "Pat"], take)
    {:ok, loop} = Cascode.new(ledger_path: ctx.path, hooks: hooks)
    [{_, pid} | _] = hooks

    for {seq, asked, answer, action} <- [
          {1, "Port?", "8110.", "reply"},
          {2, "Sky?", "Green.", "reply"},
          {3, "Hm", nil, nil}
        ] do
      by = if answer, do: %{"text" => answer}, else: %{"reason" => "interrupted"}
      input = %{"text" => asked}

      send(
        pid,
        {:cascode, %{"event" => "PostDecision", "seq" => seq, "input" => input, "action" => action, "by" => by}}
      )
    end

    {:ok, loop} = Cascode.outcome(loop, 1, %{"result" => "good"})
    {:ok, loop} = Cascode.outcome(loop, 2, %{"result" => "bad"})
    # what a session says of each changes neither
    own = &Cascode.Session.Outcome.of(%{"by" => %{"reason" => &1}}, %{})
    {:ok, loop} = Cascode.outcome(loop, 1, own.("interrupted"))
    {:ok, loop} = Cascode.outcome(loop, 2, Cascode.Session.Outcome.of(%{"action" => "reply"}, %{}))
    assert_receive {:sent, true, _}, 2000
    assert_receive {:sent, false, form}, 2000
    assert form =~ ~r/On [-0-9]{10} [0-9:]{5} UTC Pat wrote: Port\?\nThe assistant answered: 8110\./
    for no <- ["Green", "Hm", "good", "interrupted"], do: refute(form =~ no)
    Cascode.close(loop)
    refute_receive {:sent, _, _}, 300
  end

  test "how much of what memory holds comes with a message is a setting, of the tier and of a recipe", ctx do
    long = String.duplicate("m", 9000)
    input = %{"text" => "Which port?"}

    for {more, most} <- [{[], 4000}, {[result_chars: 100], 100}, {[remind_chars: 6000], 6000}] do
      File.rm(ctx.path)
      opts = [remind: fn _ -> {:ok, long} end] ++ more
      {_, _, [first]} = decide(%{ctx | backend: Loop}, ["Done."], opts, input)
      told = List.last(first["messages"])["content"]
      assert ~r/m{50,}/ |> Regex.run(told) |> hd() |> String.length() == most
    end

    table = %{
      "local" => ["l"],
      "profile" => "p",
      "classes" => %{"c" => %{"models" => %{"p" => "l/m"}, "remind_chars" => 50}}
    }

    assert Cascode.System2.Recipes.load!(table)
  end

  test "how much of a tool's result the messages after see is a setting", ctx do
    long = String.duplicate("m", 5000)

    for {more, most} <- [{[], 3000}, {[exchange_chars: 100], 100}] do
      File.rm(ctx.path)
      opts = [recall: fn _ -> {:ok, long} end] ++ more
      replies = [{"recall", %{"query" => "x"}}, "Done."]
      {_, lines, _} = decide(%{ctx | backend: Loop}, replies, opts, %{"text" => "x"})
      [told] = for %{"messages" => all} <- entries(lines, "run_end"), %{"role" => "tool", "content" => c} <- all, do: c
      assert told == String.duplicate("m", most) <> " [cut]"
    end
  end

  # a Graphboard that holds nothing of its own: what it is sent goes to the test, and `answer` says what it says
  defp graphboard(answer) do
    test = self()

    {_, port} =
      HTTP.serve(fn request, socket ->
        body = JSON.decode!(request.body)
        send(test, {request.path, request.headers["authorization"], body})
        {status, said} = answer.(request.path, body)
        HTTP.respond(socket, status, [], JSON.encode!(said))
      end)

    [url: "http://127.0.0.1:#{port}", key: fn -> "k" end, board: "talk", name: "a"]
  end

  test "memory in Graphboard: recall, a note, and what comes with a message", ctx do
    found = [
      %{
        "text" => "On 2026-12-20 15:03 UTC Pat wrote: tea?",
        "title" => "tea?",
        "said_at" => "2026-12-20T15:03:00.000000Z"
      },
      %{"text" => "no milk", "title" => nil, "said_at" => nil}
    ]

    memory =
      graphboard(fn
        "/api/recall", %{"query" => "nothing"} -> {200, %{"named" => [], "passages" => []}}
        "/api/recall", _ -> {200, %{"named" => [], "passages" => found}}
        "/api/add", _ -> {200, %{"documents" => 1}}
      end)

    replies = [{"cascode_recall", %{"query" => "drink"}}, {"cascode_note", %{"text" => "no  milk"}}, "Done."]
    {_, _, requests} = decide(ctx, replies, recall: Graphboard.recall(memory), note: Graphboard.note(memory))
    assert result(Enum.at(requests, 1)) =~ "[2026-12-20, tea?]\nOn 2026-12-20 15:03 UTC Pat wrote: tea?\n\nno milk"

    assert_received {"/api/recall", "Bearer k",
                     %{"query" => "drink", "boards" => ["talk"], "limit" => 10, "per_document" => 1}}

    assert_received {"/api/add", "Bearer k", %{"board" => "talk", "documents" => [note]}}
    assert %{"uri" => "note:a/" <> _, "text" => "no  milk", "title" => "no milk", "said_at" => _} = note

    assert Graphboard.remind(memory).("nothing", []) == {:ok, ""}
    assert_received {"/api/recall", _, %{"limit" => 4}}
    assert Graphboard.recall(memory).("nothing") == {:ok, "Nothing in memory about that."}
    {:ok, _} = Graphboard.recall([boards: ["talk", "projects"]] ++ memory).("drink")
    assert_received {"/api/recall", _, %{"boards" => ["talk", "projects"]}}
  end

  test "what the conversation still has does not come from memory again", ctx do
    ctx = %{ctx | backend: Loop}
    {one, _, _} = decide(ctx, ["At four."], [], %{"text" => "When is tea?", "private" => true})
    seq = one["seq"]
    passage = &%{"text" => &1, "uri" => "ledger:a/#{&2}", "title" => &3, "said_at" => nil, "board" => "talk"}

    found = [
      passage.("said just now", seq, "When is tea?"),
      # the same number, but of another ledger
      passage.("another talk", seq, "Is there milk?"),
      passage.("long ago", 9_999, "When is tea?")
    ]

    memory = graphboard(fn "/api/recall", _ -> {200, %{"named" => [], "passages" => found}} end)
    ask = &decide(ctx, ["Yes."], [remind: Graphboard.remind(memory)], Map.put(&1, "private", true))

    {_, _, [request]} = ask.(%{"text" => "Sure?", "earlier" => [seq]})
    assert %{"content" => told} = List.last(request["messages"])
    assert told =~ "another talk" and told =~ "long ago"
    refute told =~ "said just now"
    # one more is asked for, in place of the one left out
    assert_received {"/api/recall", _, %{"limit" => 5}}

    {_, _, [request]} = ask.(%{"text" => "Sure?"})
    assert List.last(request["messages"])["content"] =~ "said just now"
    assert_received {"/api/recall", _, %{"limit" => 4}}
  end

  test "what may be done about a thing in Graphboard is a tool, and what it answers is told", ctx do
    said =
      &%{
        "jsonrpc" => "2.0",
        "id" => &1,
        "result" => %{"content" => [%{"type" => "text", "text" => &2}], "isError" => &3}
      }

    memory =
      graphboard(fn
        "/mcp", %{"id" => id, "params" => %{"arguments" => %{"inputs" => %{"day" => _}}}} ->
          {200, said.(id, "Proposed.", false)}

        "/mcp", %{"id" => id} ->
          {200, said.(id, "Nothing was done: day is missing", true)}
      end)

    call = &{"act", %{"action" => "expect it later", "thing" => "t1", "inputs" => &1}}
    opts = [catalog: [Graphboard.act(memory)], tools: ["act"]]

    {_, lines, requests} =
      decide(%{ctx | backend: Loop}, [call.(%{}), call.(%{"day" => "2026-12-31"}), "I proposed it."], opts)

    assert [%{"function" => %{"name" => "act", "parameters" => %{"required" => ["action", "thing", "inputs"]}}}] =
             hd(requests)["tools"]

    assert ["Nothing was done: day is missing", "Proposed."] =
             for(e <- entries(lines, "step"), e["step"] == "tool", do: e["result"])

    assert_received {"/mcp", "Bearer k", %{"method" => "tools/call", "params" => %{"name" => "act"}}}
    refute inspect(Graphboard.act(memory)) =~ "Bearer"
  end

  test "Graphboard is given answers once the loop is idle, and one called bad later is taken back" do
    memory = graphboard(fn _, _ -> {200, %{}} end)
    [{_, pid} | _] = Graphboard.keep([idle: 50, person: "Pat", said_chars: 6] ++ memory)
    tell = &send(pid, {:cascode, &1})

    said =
      &%{
        "event" => "PostDecision",
        "seq" => &1,
        "input" => %{"text" => &2},
        "action" => "reply",
        "by" => %{"text" => &3}
      }

    bad = &%{"event" => "PostOutcome", "decision" => &1, "outcome" => %{"result" => "bad"}}

    tell.(said.(1, "Port?", "8110."))
    tell.(said.(2, "Sky?", "Green."))
    tell.(bad.(2))
    assert_receive {"/api/add", _, %{"board" => "talk", "nodes" => [turn], "documents" => [document]}}, 2000
    assert %{"type" => "Turn", "key" => "a/1", "name" => "Port?"} = turn
    assert %{"uri" => "ledger:a/1", "about" => ["Turn", "a/1"], "text" => text} = document
    assert text =~ ~r/\AOn [-0-9]{10} [0-9:]{5} UTC Pat wrote: Port\?\nThe assistant answered: 8110\.\z/
    assert document["title"] == "Port?"

    refute_receive {"/api/add", _, _}, 200
    tell.(bad.(1))

    assert_receive {"/api/forget", _,
                    %{"board" => "talk", "nodes" => [["Turn", "a/1"]], "documents" => ["ledger:a/1"]}},
                   2000

    refute_receive {"/api/" <> _, _, _}, 200
  end

  test "what Graphboard could not take, or take back, is tried again; a board that is not there yet is nothing to forget" do
    {:ok, down} = Agent.start_link(fn -> 1 end)
    failing? = fn -> Agent.get_and_update(down, &{&1 > 0, &1 - 1}) end

    memory =
      graphboard(fn
        _, %{"nodes" => [["Turn", "a/9"]]} -> {404, %{"error" => "not there"}}
        _, _ -> if failing?.(), do: {503, %{}}, else: {200, %{}}
      end)

    [{_, pid} | _] = Graphboard.keep([idle: 50] ++ memory)
    send(pid, {:cascode, %{"event" => "PostOutcome", "decision" => 9, "outcome" => %{"result" => "bad"}}})
    assert_receive {"/api/forget", _, _}, 2000
    refute_receive {"/api/forget", _, _}, 200

    for again <- [1, 1] do
      if again == 1, do: Agent.update(down, fn _ -> 1 end)
      send(pid, {:cascode, %{"event" => "PostOutcome", "decision" => again, "outcome" => %{"result" => "bad"}}})
      for _ <- 1..2, do: assert_receive({"/api/forget", _, %{"nodes" => [["Turn", "a/1"]]}}, 2000)
      refute_receive {"/api/forget", _, _}, 200
    end
  end

  test "an interrupted run ends at once, in a reply, a tool or a sub-agent, and the next one is whole", ctx do
    test = self()
    soon = fn _ -> spawn(fn -> Process.sleep(50) && Cascode.interrupt(test) end) && :ok end
    stuck = fn _ -> Cascode.interrupt(test) && Process.sleep(:infinity) end
    recall = {"cascode_recall", %{"query" => "q"}}
    reader = %{"reader" => [description: "reads", recall: stuck]}

    for {replies, opts} <- [
          {[:hang], [hooks: [{"PreModelCall", soon}]]},
          {[recall], [recall: stuck]},
          {[{"cascode_delegate", %{"agent" => "reader", "brief" => "b"}}, recall], [delegates: reader]}
        ] do
      File.rm(ctx.path)
      {hooks, opts} = Keyword.pop(opts, :hooks, [])
      {decision, lines, _} = decide(ctx, replies, opts ++ [folder: ctx.dir, time: 60_000], %{"text" => "x"}, hooks)
      assert %{"tier" => "abstain", "by" => %{"reason" => "interrupted", "ms" => ms}} = decision
      assert ms < 10_000
      assert %{"reason" => "interrupted", "run" => 1} = List.last(entries(lines, "run_end"))
      assert Path.wildcard(Path.join(ctx.dir, "cascode-*")) == []
    end

    assert {%{"action" => "reply"}, _, _} = decide(ctx, ["Done."], [])
  end

  test "the loop ends with the run that started it, and takes nothing from a sub-agent it stopped", ctx do
    test = self()
    remember = fn _ -> send(test, {:loop, self()}) && Process.sleep(:infinity) end
    opts = [backend: {Loop, []}, recall: remember, time: 500]
    {decision, _, _} = decide(%{ctx | backend: Loop}, [{"cascode_recall", %{"query" => "q"}}], opts)
    assert decision["by"]["reason"] =~ "out of time"
    assert_received {:loop, pid}
    refute Process.alive?(pid)

    ask = &{"cascode_delegate", %{"agent" => "reader", "brief" => &1}}
    reader = [description: "reads", workspace: ctx.files, steps: 1]
    replies = [ask.("one"), {"cascode_read", %{"path" => "a.txt"}}, ask.("two"), "two is done", "Done."]
    opts = [backend: {Loop, []}, delegates: %{"reader" => reader}]
    {decision, lines, requests} = decide(%{ctx | backend: Loop}, replies, opts)
    assert decision["by"]["text"] == "Done."
    assert result(Enum.at(requests, 2)) =~ "out of steps (1)"
    assert result(List.last(requests)) =~ "two is done"
    ends = entries(lines, "run_end")
    assert [%{"steps" => 1}, %{"steps" => 1}, %{"steps" => 3}] = Enum.take(ends, -3)
  end

  test "calls in one reply are all answered, and arguments that are not JSON are told what is taken", ctx do
    replies = [[{"cascode_read", %{"path" => "a.txt"}}, {"cascode_ledger", %{"seq" => 1}}], "Done."]
    {_, _, [_, second]} = decide(%{ctx | backend: Loop}, replies, backend: {Loop, []})
    assert ["call_1_1", "call_1_2"] = for(%{"role" => "tool"} = m <- second["messages"], do: m["tool_call_id"])

    run = %{
      task: "t",
      messages: [%{"role" => "user", "content" => "t"}],
      prompt: "p",
      model: "m",
      tools: [],
      added: fn -> [] end,
      call: fn "read", "{oops" -> "read cannot take that" end,
      ask: fn
        %{"messages" => [_]} ->
          {:ok, %{"text" => "", "tool_calls" => [%{"name" => "read", "arguments" => "{oops"}]}}

        %{"messages" => [_, _, %{"content" => "read cannot take that"}]} ->
          {:ok, %{"text" => "half an ans", "tool_calls" => [], "finish" => "length"}}
      end
    }

    assert Loop.run(run, []) == {:error, "the model's answer was cut off"}
  end

  test "a model that says nothing after a tool is asked once, and the same call is not run for ever", ctx do
    ctx = %{ctx | backend: Loop}
    read = {"read", %{"path" => "a.txt"}}
    {decision, _, [_, _, asked]} = decide(ctx, [read, "", "It is 7421."], [])
    assert decision["by"]["text"] == "It is 7421."
    assert last(asked) =~ "said nothing"
    {decision, _, _} = decide(ctx, [read, "", ""], [])
    assert decision["by"]["reason"] == "the model ended without an answer"

    File.rm!(ctx.path)
    {_, lines, requests} = decide(ctx, [read, read, read, read, "Done."], [])
    assert length(steps(lines, "tool")) == 3
    assert result(List.last(requests)) =~ "three times"
  end

  test "a reply that was cut in on stands as far as it was heard, and the next message goes with the rest", ctx do
    ctx = %{ctx | backend: Loop}
    text = "The code is 7421. It was changed on Monday."
    test = self()

    for {heard, said, unsaid} <- [
          {"The code is 7421.", "The code is 7421.", "It was changed on Monday."},
          {"", "(stopped before anything was heard)", text},
          {nil, text, nil}
        ] do
      File.rm(ctx.path)
      watch = spawn_link(fn -> receive(do: ({:cascode, _} -> Cascode.interrupt(test, heard))) end)
      {one, lines, _} = decide(ctx, [{:slow, text}], [], %{"text" => "The code?"}, [{"ModelText", watch}])
      assert %{"tier" => "abstain", "by" => %{"reason" => "interrupted"}} = one
      assert [%{"cut_off" => true} = ended] = entries(lines, "run_end")
      assert ended["unsaid"] == unsaid

      {_, _, [request]} = decide(ctx, ["Sure."], [], %{"text" => "Wait, which?", "earlier" => [one["seq"]]})
      assert [_, %{"content" => "The code?"}, %{"role" => "assistant", "content" => ^said}, now] = request["messages"]
      assert now["content"] =~ "Wait, which?"
      assert now["content"] =~ "You were cut off"
      if unsaid, do: assert(now["content"] =~ unsaid), else: refute(now["content"] =~ "Not heard")
    end
  end

  test "one that was cut in on with a tool at work says so to the next", ctx do
    ctx = %{ctx | backend: Loop}
    test = self()
    stuck = fn _ -> Cascode.interrupt(test) && Process.sleep(:infinity) end
    {one, _, _} = decide(ctx, [{"recall", %{"query" => "q"}}], [recall: stuck], %{"text" => "x"})
    {_, _, [request]} = decide(ctx, ["Yes."], [], %{"text" => "and?", "earlier" => [one["seq"]]})
    assert last(request) =~ "You were using recall"
  end

  test "what is added while it works is read before its next turn, or has it go on", ctx do
    test = self()
    add = fn _ -> Cascode.add(test, "in Celsius") && Process.sleep(50) && {:ok, "warm"} end

    {decision, lines, requests} =
      decide(ctx, [{"cascode_recall", %{"query" => "q"}}, "20 degrees.", "Yes."], recall: add)

    assert [%{"text" => "in Celsius"}] = steps(lines, "added")

    if ctx.backend == Loop do
      assert [_, %{"messages" => second}] = requests
      assert %{"role" => "user", "content" => "in Celsius"} = List.last(second)
    else
      assert length(requests) == 3
      assert decision["by"]["text"] =~ "Yes."
    end
  end

  test "held, it shows nothing more and starts nothing until it may go on, and that time does not count", ctx do
    ctx = %{ctx | backend: Loop}
    test = self()

    held = fn _ ->
      Cascode.hold(test)
      spawn(fn -> Process.sleep(700) && Cascode.go_on(test) end)
      Process.sleep(20)
      {:ok, "x"}
    end

    began = System.monotonic_time(:millisecond)
    {decision, _, _} = decide(ctx, [{"recall", %{"query" => "q"}}, "Done."], recall: held, time: 600)
    assert decision["by"]["text"] == "Done."
    assert System.monotonic_time(:millisecond) - began >= 700

    # and it can be stopped while it is held
    stop = fn _ -> Cascode.hold(test) && Cascode.interrupt(test) && Process.sleep(:infinity) end
    {decision, _, _} = decide(ctx, [{"recall", %{"query" => "q"}}], recall: stop)
    assert decision["by"]["reason"] == "interrupted"
  end

  test "the harness is Goose, and Claude Code for Anthropic's own models", ctx do
    alias Cascode.System2.{Backend, ClaudeCode, Goose}
    own = [goose: [cmd: "/g"], claude: [cmd: "/c"]]
    assert Backend.harness("claude-haiku-5-5", own) == {ClaudeCode, [cmd: "/c"]}
    assert Backend.harness("gemma/gemma", own) == {Goose, [cmd: "/g"]}
    {decision, lines, _} = decide(ctx, ["x"], backend: {:acp, goose: [cmd: "/no/such/goose"]})
    assert decision["action"] == nil
    assert [%{"backend" => "Cascode.System2.Goose"}] = entries(lines, "run")

    run = %{model_url: "http://127.0.0.1:1/v1", model: "m", token: "t", home: ctx.dir, steps: 6}
    %{cmd: "goose", args: ["acp"], env: env} = Goose.launch(run, [])
    assert %{"OPENAI_HOST" => "http://127.0.0.1:1", "OPENAI_BASE_PATH" => "v1/chat/completions"} = env
    config = env["GOOSE_PATH_ROOT"] |> Path.join("config/config.yaml") |> File.read!() |> JSON.decode!()
    assert Enum.all?(config["extensions"], fn {_, e} -> e["enabled"] == false end)
  end

  test "OpenCode is started with every tool but ours denied, and no secret from this environment" do
    run = %{model_url: "http://127.0.0.1:1/v1", model: "m", token: "t", prompt: "p", home: "/h", time: 1000}
    %{cmd: "opencode", args: ["acp" | _], env: env} = OpenCode.launch(run, [])
    config = JSON.decode!(env["OPENCODE_CONFIG_CONTENT"])
    assert config["agent"]["system2"]["permission"] == %{"*" => "deny", "cascode_*" => "allow"}
    assert config["enabled_providers"] == ["cascode"]
    assert env["HOME"] == "/h"
  end

  test "an agent's environment is only what it is given" do
    System.put_env("CASCODE_TEST_SECRET", "hidden")
    acp = Cascode.ACP.open(%{cmd: "env", args: [], env: %{"GIVEN" => "1"}}, System.tmp_dir!())
    lines = env_lines(acp.port, [])
    assert "GIVEN=1" in lines
    refute Enum.any?(lines, &String.contains?(&1, "hidden"))
  after
    System.delete_env("CASCODE_TEST_SECRET")
  end

  test "an agent whose owner is killed is killed too" do
    test = self()

    owner =
      spawn(fn ->
        acp = Cascode.ACP.open(%{cmd: "sleep", args: ["60"], env: %{}}, System.tmp_dir!())
        send(test, Port.info(acp.port, :os_pid))
        Process.sleep(:infinity)
      end)

    assert_receive {:os_pid, pid}
    assert alive?(pid)
    Process.exit(owner, :kill)
    assert Enum.any?(1..100, fn _ -> Process.sleep(20) && not alive?(pid) end)
  end

  defp alive?(pid), do: match?({_, 0}, System.cmd("kill", ["-0", "#{pid}"], stderr_to_stdout: true))

  defp env_lines(port, acc) do
    receive do
      {^port, {:data, {:eol, line}}} -> env_lines(port, [line | acc])
      {^port, {:exit_status, 0}} -> acc
    end
  end

  test "the client reads a chunked answer" do
    {:ok, listener} = :gen_tcp.listen(0, [:binary, ip: {127, 0, 0, 1}, active: false])
    {:ok, port} = :inet.port(listener)

    spawn_link(fn ->
      {:ok, s} = :gen_tcp.accept(listener)
      {:ok, _} = :gen_tcp.recv(s, 0)
      :gen_tcp.send(s, "HTTP/1.1 200 OK\r\ntransfer-encoding: chunked\r\n\r\n5\r\nhe\nlo\r\n")
      :gen_tcp.send(s, "A;x=1\r\n, world\r\n!\r\n0\r\n\r\n")
      :gen_tcp.close(s)
    end)

    assert HTTP.fetch("GET", "http://127.0.0.1:#{port}/", [], "") == {:ok, 200, "he\nlo, world\r\n!"}
  end
end
