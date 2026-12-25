defmodule Cascode.OffRecordTest do
  # a conversation of which nothing is kept, and the model that a person chooses
  use ExUnit.Case, async: true

  alias Cascode.{JSON, Ledger, Session, StubGateway}
  alias Cascode.System2.Loop
  alias Cascode.Tier.System2

  @moduletag :tmp_dir

  setup %{tmp_dir: tmp} do
    for dir <- ["files", "runs"], do: File.mkdir_p!(Path.join(tmp, dir))
    File.write!(Path.join(tmp, "files/a.txt"), "the code is 7421\n")
    %{path: Path.join(tmp, "ledger.jsonl")}
  end

  defp session(ctx, replies, own \\ [], more \\ []) do
    {gateway, requests} = StubGateway.start(replies, Loop)
    test = self()
    told = fn what -> fn text -> {:ok, send(test, {what, text}) && "done"} end end

    outside = %{
      name: "mail",
      description: "sends",
      parameters: %{"type" => "object"},
      for: [:private],
      run: told.(:mail)
    }

    base = [
      gateway: gateway,
      model: "local/q",
      local: ["local"],
      api_key: "any-key",
      private_key: "local-key",
      labels: true,
      prompt: "You help.",
      workspace: Path.join(ctx.tmp_dir, "files"),
      folder: Path.join(ctx.tmp_dir, "runs"),
      recall: told.(:recall),
      note: told.(:note),
      catalog: [outside],
      delegates: %{
        "cloud" => [description: "looks up", model: "cloud/haiku", catalog: [outside]],
        "reader" => [description: "reads"]
      },
      time: 20_000
    ]

    loop = fn -> [ledger_path: ctx.path, tiers: [{System2, Keyword.merge(base, own)}], hooks: [{:all, test}]] end
    {start_supervised!({Session, [loop: loop] ++ more}, restart: :temporary), requests}
  end

  defp said(session, text) do
    {:ok, id} = Session.say(session, text)
    Session.await(session, id, 10_000)
  end

  defp tools(request), do: for(t <- request["tools"], do: t["function"]["name"])

  test "off the record, nothing is written, told or sent", ctx do
    {session, requests} = session(ctx, [{"read", %{"path" => "a.txt"}}, "It is 7421."])
    before = File.read!(ctx.path)
    {:ok, off} = Session.off_record(session)
    assert Session.off_record?(off) and not Session.off_record?(session)

    assert %{state: :answered, reply: "It is 7421."} = said(off, "PSST what is the code?")
    # it goes on from what was said, as any conversation does
    assert %{state: :answered} = said(off, "And again?")
    [first | _] = all = requests.()
    assert JSON.encode!(List.last(all)["messages"]) =~ "PSST"

    assert Enum.all?(all, &(&1["key"] == "Bearer local-key" and &1["model"] == "local/q"))
    assert "read" in tools(first) and "recall" in tools(first)
    assert tools(first) -- ~w(note find_tools use_tool mail) == tools(first)
    text = JSON.encode!(first)
    assert text =~ "off the record" and text =~ "reader" and not (text =~ "cloud")

    assert File.read!(ctx.path) == before
    assert File.ls!(Path.join(ctx.tmp_dir, "runs")) == []
    refute_received {:cascode, _}
    refute_received {:note, _}
    assert Session.view(session).turns == []
    assert {:error, _} = Session.off_record(off)
  end

  test "it is gone with whoever asked for it", ctx do
    {session, _} = session(ctx, ["Yes."])
    test = self()

    asker =
      spawn(fn ->
        {:ok, off} = Session.off_record(session)
        said(off, "Hello?")
        send(test, {:off, off, Session.loop(off).ledger.pid})
        receive(do: (:close -> :ok))
      end)

    assert_receive {:off, off, ledger}, 10_000
    refs = for pid <- [off, ledger], do: Process.monitor(pid)
    send(asker, :close)
    for ref <- refs, do: assert_receive({:DOWN, ^ref, _, _, _}, 2_000)
    assert Process.alive?(session)
  end

  test "with a table of recipes the tools that are gone are gone from them too", ctx do
    recipe = &%{"models" => %{"local only" => "local/q"}, "tools" => &1}
    table = %{"local" => ["local"], "classes" => %{"main" => recipe.(~w(read note mail delegate))}}

    {session, requests} =
      session(ctx, ["Yes."],
        recipes: table,
        class: "main",
        delegates: %{
          "cloud" => [description: "away", model: "cloud/haiku", class: nil, catalog: [%{name: "x", for: [:open]}]]
        }
      )

    {:ok, off} = Session.off_record(session)
    assert %{state: :answered} = said(off, "Hello?")
    assert [%{"tools" => [%{"function" => %{"name" => "read"}}]}] = requests.()
  end

  test "a gateway's models are those that chat or decide, with what is known to be free" do
    text = &%{"output_modalities" => [&1]}

    list = [
      %{"id" => "a/chat", "architecture" => text.("text"), "pricing" => %{"prompt" => "0", "completion" => "0.0"}},
      %{
        "id" => "a/paid-decision-maker",
        "architecture" => text.("text"),
        "pricing" => %{"prompt" => "0", "completion" => "0.000001"}
      },
      %{"id" => "a/picks", "architecture" => text.("decisions"), "pricing" => %{"prompt" => 0, "completion" => 0}},
      %{"id" => "a/vectors", "architecture" => text.("embeddings")},
      %{"id" => "b/some-Decider-v1"},
      %{"id" => "b/unknown"}
    ]

    {_, port} =
      Cascode.HTTP.serve(fn _, socket ->
        Cascode.HTTP.respond(socket, 200, [], Cascode.JSON.encode!(%{"data" => list}))
      end)

    opts = %{
      gateway: "http://127.0.0.1:#{port}/v1",
      private: false,
      api_key: nil,
      private_key: nil,
      local: ["a"],
      recipes: nil,
      profile: nil
    }

    {:ok, models} = Cascode.System2.Models.list(opts, false)

    assert for(m <- models, do: {m["id"], m["does"], m["free"]}) == [
             {"a/chat", "chat", true},
             {"a/paid-decision-maker", "chat", false},
             {"a/picks", "decide", true},
             {"b/some-Decider-v1", "decide", false},
             {"b/unknown", "chat", false}
           ]
  end

  test "a chosen model answers what may go to it", ctx do
    {session, requests} = session(ctx, ["Yes."])
    assert {:error, _} = Session.configure(session, %{"model" => "two words"})

    assert Session.models(session) ==
             {:ok,
              [
                %{"id" => "local/q", "local" => true, "may" => true, "does" => "chat", "free" => false},
                %{"id" => "local/small", "local" => true, "may" => true, "does" => "chat", "free" => false},
                %{"id" => "cloud/haiku", "local" => false, "may" => false, "does" => "chat", "free" => false}
              ]}

    {:ok, _} = Session.configure(session, %{"model" => "local/small"})
    said(session, "One?")
    # what is private does not go there, whoever chose it
    {:ok, _} = Session.configure(session, %{"model" => "cloud/haiku"})
    said(session, "Two?")
    Session.new(session)
    :ok = Session.mark(session)
    assert {:ok, [_, _, %{"id" => "cloud/haiku", "may" => true}]} = Session.models(session)
    said(session, "Three?")
    # one outside is offered neither files nor memory
    [local, _, outside] = requests.()
    assert ["read", "recall"] -- tools(local) == []
    assert tools(outside) -- ["read", "recall", "mail"] == tools(outside)
    # off the record it is private again
    {:ok, off} = Session.off_record(session)
    said(off, "Four?")
    {:ok, _} = Session.configure(session, %{"model" => nil})
    said(session, "Five?")

    assert for(r <- requests.(), do: {r["model"], r["key"]}) == [
             {"local/small", "Bearer local-key"},
             {"local/q", "Bearer local-key"},
             {"cloud/haiku", "Bearer any-key"},
             {"local/q", "Bearer local-key"},
             {"local/q", "Bearer local-key"}
           ]
  end

  test "a ledger in memory is one like any other, without a file" do
    {:ok, ledger} = Ledger.open(:memory)
    {:ok, 1, _} = Ledger.append(ledger, %{"kind" => "a"})
    {:ok, 2, _} = Ledger.append(ledger, %{"kind" => "run_end", "run" => 1})
    assert Ledger.fetch(ledger, 1) == %{"kind" => "a"} and Ledger.fetch(ledger, 3) == nil
    assert Ledger.run_end(ledger, 1)["kind"] == "run_end"
    assert [%{"seq" => 1}, %{"seq" => 2}] = Ledger.read(ledger.path)
    assert Ledger.verify(ledger.path) == {:ok, 2}
  end
end
