defmodule Cascode.RemoteTest do
  # a sub-agent that something else runs, at a socket: a scripted one here
  use ExUnit.Case, async: true

  alias Cascode.{JSON, Ledger, StubGateway}
  alias Cascode.Session.Outcome
  alias Cascode.System2.Remote

  setup do
    dir = Path.join(System.tmp_dir!(), "remote-#{System.unique_integer([:positive])}")
    File.mkdir_p!(Path.join(dir, "files"))
    File.write!(Path.join(dir, "files/a.txt"), "the code is 7421\n")
    on_exit(fn -> File.rm_rf!(dir) end)
    %{dir: dir, files: Path.join(dir, "files"), path: Path.join(dir, "ledger.jsonl")}
  end

  defp decide(ctx, replies, opts) do
    {gateway, requests} = StubGateway.start(replies, Cascode.System2.Loop)
    base = [gateway: gateway, model: "m", api_key: "gateway-key", private_key: "local-key", local: ["m"]]

    {:ok, loop} =
      Cascode.new(
        ledger_path: ctx.path,
        tiers: [{Cascode.Tier.System2, Keyword.merge(base, opts)}],
        hooks: ctx[:hooks] || []
      )

    {decision, loop} = Cascode.decide(loop, %{"text" => "Have it fixed."})
    Cascode.close(loop)
    assert {:ok, _} = Ledger.verify(ctx.path)
    {decision, Ledger.read(ctx.path), requests.()}
  end

  defp entries(lines, kind), do: for(%{"entry" => %{"kind" => ^kind} = e} <- lines, do: e)
  defp last(request), do: Enum.find_value(Enum.reverse(request["messages"]), &(&1["role"] == "tool" && &1["content"]))

  defp remote(ctx, script, opts \\ []) do
    path = Path.join(ctx.dir, "a.sock")

    {:ok, listener} =
      :gen_tcp.listen(0, [
        :binary,
        ip: {:local, path},
        packet: :line,
        buffer: 1_048_576,
        active: false,
        exit_on_close: false
      ])

    test = self()

    pid =
      spawn_link(fn ->
        {:ok, s} = :gen_tcp.accept(listener)
        :gen_tcp.close(listener)
        script.(s)
        send(test, {:left, :gen_tcp.recv(s, 0)})
      end)

    :ok = :gen_tcp.controlling_process(listener, pid)
    backend = {Remote, socket: path, cwd: "/work", for: opts[:for] || [:private]}
    coder = [description: "codes", backend: backend] ++ Keyword.take(opts, [:steps, :time])
    call = {"delegate", %{"agent" => "coder", "brief" => "Fix it."}}
    decide(ctx, [call, "Done."], delegates: %{"coder" => coder})
  end

  # what a session makes of these lines
  defp agents(decision, lines) do
    agents = Enum.reduce(lines, %{}, &Outcome.hear(&2, &1["seq"], &1["entry"]))
    Outcome.of(decision, %{agents: agents})["agents"]
  end

  defp hear(s) do
    {:ok, line} = :gen_tcp.recv(s, 0)
    JSON.decode!(line)
  end

  defp tell(s, message), do: :gen_tcp.send(s, [JSON.encode!(message), "\n"])
  defp answer(s, result), do: tell(s, %{"id" => hear(s)["id"], "result" => result})
  defp update(s, update), do: tell(s, %{"method" => "session/update", "params" => %{"update" => update}})

  defp greet(s) do
    answer(s, %{"protocolVersion" => 1})
    %{"method" => "session/new", "id" => id, "params" => %{"cwd" => "/work", "mcpServers" => []}} = hear(s)
    tell(s, %{"id" => id, "result" => %{"sessionId" => "s"}})
    %{"method" => "session/prompt", "params" => %{"prompt" => [%{"text" => "Fix it."}]}} = prompt = hear(s)
    prompt["id"]
  end

  defp work(s) do
    usage = %{"usage" => %{"inputTokens" => 100, "outputTokens" => 10}}
    chunk = %{"sessionUpdate" => "agent_message_chunk", "content" => %{"type" => "text", "text" => ""}}
    update(s, Map.put(chunk, "_meta", usage))
    update(s, %{"sessionUpdate" => "tool_call", "toolCallId" => "1", "title" => "Grep", "status" => "pending"})
    said = [%{"type" => "content", "content" => %{"type" => "text", "text" => "found"}}]
    about = %{"title" => "Grep in repos/cascode", "rawInput" => %{"pattern" => "x"}}
    done = %{"sessionUpdate" => "tool_call_update", "toolCallId" => "1", "status" => "completed", "content" => said}
    update(s, Map.merge(done, about))
  end

  # longer than the socket's buffer, so it comes in parts
  defp patch, do: "diff --git a/x b/x\n" <> String.duplicate("+line\n", 300_000)

  defp changes(s) do
    {:error, :closed} = :gen_tcp.recv(s, 0)
    change = %{"repository" => "repos/x", "base" => "abc", "patch" => patch()}
    tell(s, %{"method" => "_changes", "params" => %{"changes" => [change]}})
  end

  test "its steps, report and changes come back, and its work is counted", ctx do
    {decision, lines, requests} =
      remote(Map.put(ctx, :hooks, [{"PostToolUse", self()}]), &finish/1)

    assert %{"tokens" => 330, "steps" => 3} = decision["by"]
    steps = entries(lines, "step")
    tool = Enum.find(steps, &(&1["step"] == "backend_tool"))
    assert %{"tool" => "Grep in repos/cascode", "result" => "found", "ok" => true} = tool

    assert [%{"repository" => "repos/x", "base" => "abc"} = change] =
             Enum.find(steps, &(&1["step"] == "changes"))["changes"]

    assert change["patch"] == patch()
    assert last(List.last(requests)) =~ "All fixed."
    assert last(List.last(requests)) =~ "not applied (ledger entry"
    assert_received {:cascode, %{"event" => "PostToolUse", "tool" => "Grep in repos/cascode"}}

    assert [%{"agent" => "coder", "ended" => "done", "tokens" => 110, "changed" => ["repos/x"]}] =
             agents(decision, lines)
  end

  defp finish(s) do
    id = greet(s)
    work(s)
    update(s, %{"sessionUpdate" => "agent_message_chunk", "content" => %{"type" => "text", "text" => "All fixed."}})
    tell(s, %{"id" => id, "result" => %{"stopReason" => "end_turn"}})
    changes(s)
  end

  test "one that passes a cap is stopped, and what it changed is kept", ctx do
    script = fn s ->
      greet(s)
      work(s)
      changes(s)
    end

    for {cap, why} <- [{[steps: 1], "out of steps"}, {[time: 500], "out of time"}] do
      {decision, lines, requests} = remote(ctx, script, cap)
      assert Enum.find(entries(lines, "step"), &(&1["step"] == "changes"))
      assert last(List.last(requests)) =~ why
      # in one line, without the patch
      assert %{"ended" => "capped", "why" => said, "changed" => ["repos/x"]} = List.last(agents(decision, lines))
      assert said =~ why and byte_size(said) < 60
      assert_receive {:left, {:error, :closed}}
      File.rm(Path.join(ctx.dir, "a.sock"))
    end
  end

  test "one that hangs up, or is not there, is a report of that", ctx do
    {decision, lines, requests} = remote(ctx, &:gen_tcp.close/1)
    assert [%{"ended" => "failed", "why" => _} = agent] = agents(decision, lines)
    refute Map.has_key?(agent, "changed")
    assert last(List.last(requests)) =~ "closed the connection"
    # its socket is still in the folder, and nobody listens
    backend = {Remote, socket: Path.join(ctx.dir, "a.sock"), cwd: "/", for: [:private]}
    call = {"delegate", %{"agent" => "coder", "brief" => "Fix it."}}
    {_, _, requests} = decide(ctx, [call, "Done."], delegates: %{"coder" => [backend: backend]})
    assert last(List.last(requests)) =~ "busy with another job, or down"
  end

  test "a task it is not for is not given to it, and it must say which those are", ctx do
    backend = {Remote, socket: "/none", cwd: "/", for: [:open]}
    call = {"delegate", %{"agent" => "coder", "brief" => "Fix it."}}
    {_, _, requests} = decide(ctx, [call, "Done."], delegates: %{"coder" => [backend: backend]})
    assert last(List.last(requests)) =~ "not for a task that is private"

    assert_raise ArgumentError, ~r/which tasks it is for/, fn ->
      Remote.connect(socket: "/", cwd: "/")
    end
  end
end
