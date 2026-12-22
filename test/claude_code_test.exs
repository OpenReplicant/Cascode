defmodule Cascode.ClaudeCodeTest do
  use ExUnit.Case, async: true
  alias Cascode.{Ledger, StubBackend, StubGateway}
  alias Cascode.System2.ClaudeCode

  @moduletag :tmp_dir

  test "Claude Code gets Cascode's tools and none of its own, nothing of whoever is signed in, and no private task" do
    about = %{model: "claude-haiku-5-5", prompt: "Be brief.", home: "/h", steps: 7, model_url: "u", token: "t", time: 1}
    launch = ClaudeCode.launch(about, claude: "/bin/claude")
    assert %{cmd: "claude-agent-acp", for: [:open], session: %{"_meta" => meta}} = launch
    assert meta["systemPrompt"] == "Be brief."

    assert %{
             "tools" => [],
             "allowedTools" => ["mcp__cascode"],
             "settings" => %{"permissions" => %{"deny" => ["Read"]}},
             "settingSources" => [],
             "strictMcpConfig" => true,
             "maxTurns" => 7,
             "model" => "claude-haiku-5-5"
           } = meta["claudeCode"]["options"]

    assert launch.env["CLAUDE_CODE_EXECUTABLE"] == "/bin/claude"
    refute Enum.any?(launch.env, fn {_, v} -> v in ["u", "t"] end)
  end

  defp decide(tmp, input, opts) do
    {gateway, requests} = StubGateway.start(["Port 8090."], StubBackend)
    path = Path.join(tmp, "l.jsonl")
    tier = {Cascode.Tier.System2, [gateway: gateway, model: "m", steps: 9] ++ opts}
    {:ok, loop} = Cascode.new(ledger_path: path, tiers: [tier])
    {decision, loop} = Cascode.decide(loop, input)
    Cascode.close(loop)
    {decision, for(%{"entry" => e} <- Ledger.read(path), do: e), requests.()}
  end

  test "an agent with a model of its own is told the cap on steps, and what it reports is counted", %{tmp_dir: tmp} do
    {d, entries, _} = decide(tmp, %{"text" => "Which port?", "private" => false}, backend: {StubBackend, for: [:open]})
    assert %{"action" => "reply", "by" => %{"text" => "Port 8090.", "cost" => 0.25}} = d
    # the stub gives the cap back as its input tokens
    assert %{"usage" => %{"prompt" => 1009, "completion" => 7}, "cost" => 0.25} =
             entries |> Enum.filter(&(&1["step"] == "model")) |> List.last()
  end

  test "a task is never the first thing in a message, where a program would take it as a command", %{tmp_dir: tmp} do
    {_, _, [request]} =
      decide(tmp, %{"text" => "/plugin install x", "private" => false}, backend: {StubBackend, []})

    assert %{"content" => "Task: /plugin install x"} = List.last(request["messages"])
  end

  test "past the cap on tokens the run fails, and a run that was stopped is counted all the same", %{tmp_dir: tmp} do
    input = %{"text" => "Which port?", "private" => false}
    {d, _, _} = decide(tmp, input, tokens: 500, backend: {StubBackend, for: [:open]})
    assert %{"action" => nil, "by" => %{"reason" => "out of tokens (500)", "cost" => 0.25}} = d

    {d, _, _} = decide(tmp, input, backend: {StubBackend, for: [:open], mode: "limit"})
    assert %{"action" => nil, "by" => %{"reason" => "the backend failed: too many turns"} = by} = d
    assert %{"steps" => 1, "tokens" => 4000, "cost" => 0.5} = by
  end

  test "nor does an open task under the profile that keeps to local models", %{tmp_dir: tmp} do
    recipes = %{"local" => ["m"], "classes" => %{"c" => %{"models" => %{"local only" => "m"}}}}
    opts = [recipes: recipes, profile: "local only", backend: {StubBackend, for: [:open]}]
    {d, _, requests} = decide(tmp, %{"text" => "Which port?", "private" => false}, opts)
    assert %{"action" => nil, "by" => %{"reason" => "the agent is not for a task that is private"}} = d
    assert requests == []
  end

  test "a private task never reaches it, marked or not", %{tmp_dir: tmp} do
    for input <- [%{"text" => "Which port?"}, %{"text" => "Which port?", "private" => true}] do
      {d, _, requests} = decide(tmp, input, local: ["m"], backend: {StubBackend, for: [:open]})
      assert %{"action" => nil, "by" => %{"reason" => "the agent is not for a task that is private"}} = d
      assert requests == []
    end
  end
end
