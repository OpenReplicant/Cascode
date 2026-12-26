defmodule Cascode.LabelsTest do
  # what `labels: true` holds to, against a scripted model on 127.0.0.1: "local/q" is on this machine, "cloud/haiku" not
  use ExUnit.Case, async: true

  alias Cascode.{JSON, Ledger, Session, StubBackend, StubGateway}
  alias Cascode.System2.{Graphboard, Loop}
  alias Cascode.Tier.System2

  @moduletag :tmp_dir

  @open %{"text" => "Look it up for the project.", "private" => false}
  @private %{"text" => "Look it up for me."}

  setup %{tmp_dir: tmp} do
    for {dir, file, text} <- [{"mine", "diary.txt", "SECRET-7421\n"}, {"public", "notes.txt", "the port is 8120\n"}] do
      File.mkdir_p!(Path.join(tmp, dir))
      File.write!(Path.join([tmp, dir, file]), text)
    end

    %{mine: Path.join(tmp, "mine"), public: Path.join(tmp, "public"), path: Path.join(tmp, "ledger.jsonl")}
  end

  defp cloud(ctx, more \\ []),
    do: [description: "looks public things up", model: "cloud/haiku", workspace: ctx.public, open: [:workspace]] ++ more

  defp reader(ctx, more \\ []), do: [description: "reads my files", workspace: ctx.mine] ++ more

  defp system2(ctx, gateway, own) do
    base = [
      gateway: gateway,
      model: "local/q",
      local: ["local"],
      api_key: "any-key",
      private_key: "local-key",
      labels: true,
      workspace: ctx.mine,
      delegates: %{"cloud" => cloud(ctx), "reader" => reader(ctx)},
      time: 20_000
    ]

    {System2, Keyword.merge(base, own)}
  end

  # one input with the given model replies: the decision, the ledger's entries and the requests
  defp decide(ctx, replies, input, own \\ []) do
    {gateway, requests} = StubGateway.start(replies, Loop)
    {:ok, loop} = Cascode.new(ledger_path: ctx.path, tiers: [system2(ctx, gateway, own)])
    {decision, loop} = Cascode.decide(loop, input)
    Cascode.close(loop)
    {decision, entries(ctx), requests.()}
  end

  defp entries(ctx), do: for(%{"entry" => e} <- Ledger.read(ctx.path), do: e)
  defp kind(entries, kind), do: Enum.filter(entries, &(&1["kind"] == kind))
  defp to(agent, brief), do: {"delegate", %{"agent" => agent, "brief" => brief}}
  defp read(path), do: {"read", %{"path" => path}}
  defp outside(requests), do: Enum.filter(requests, &(&1["model"] == "cloud/haiku"))
  defp said(request), do: JSON.encode!(request["messages"])
  defp last(request), do: List.last(request["messages"])["content"]
  defp tools(request), do: for(t <- request["tools"] || [], do: t["function"]["name"])

  defmodule Starts do
    @behaviour Cascode.Tier
    def init(_, _), do: {:ok, nil}
    def decide(_, _), do: {:abstain, %{"start" => %{"agent" => "cloud"}}}
  end

  test "a sub-agent that a step starts is held the same way", ctx do
    {gateway, requests} = StubGateway.start(["Done."], Loop)
    {:ok, loop} = Cascode.new(ledger_path: ctx.path, tiers: [{Starts, []}, system2(ctx, gateway, [])])
    Cascode.decide(loop, @private)
    assert [%{"model" => "local/q"}] = requests.()

    assert [%{"tool" => "delegate", "ok" => false, "result" => "cloud was refused" <> _}] =
             Enum.filter(entries(ctx), &(&1["step"] == "tool"))
  end

  test "what is not marked is private: nothing outside is called, the model is told, and the local one works", ctx do
    replies = [to("cloud", "find the port"), to("reader", "find the port"), "8120.", "It is 8120."]
    {decision, entries, requests} = decide(ctx, replies, @private)

    assert decision["action"] == "reply"
    assert outside(requests) == []
    assert Enum.all?(requests, &(&1["key"] == "Bearer local-key"))
    assert last(Enum.at(requests, 1)) =~ "cloud was refused: this conversation is private"
    assert last(Enum.at(requests, 1)) =~ "on this machine instead"
    assert [_, %{"agent" => "reader"}] = kind(entries, "run")
    assert kind(entries, "sent") == []
  end

  test "asking again after a refusal is refused again", ctx do
    again = to("cloud", "find the port")
    {_, entries, requests} = decide(ctx, [again, again, again, "No."], @private)
    assert outside(requests) == []
    assert Enum.count(entries, &(&1["step"] == "tool" and &1["result"] =~ "was refused")) == 3
  end

  test "in project work, one outside gets only its brief, and it is in the ledger with what it read", ctx do
    replies = [to("cloud", "which port?"), read("notes.txt"), "8120.", "It is 8120."]
    {decision, entries, [first, sub, sub2, _]} = decide(ctx, replies, @open)

    assert %{"model" => "cloud/haiku", "key" => "Bearer any-key"} = sub
    assert [%{"role" => "system"}, %{"role" => "user", "content" => "which port?"}] = sub["messages"]
    refute said(sub2) =~ "Look it up"
    assert said(sub2) =~ "the port is 8120"
    # the ledger tool would show it the conversation
    assert "ledger" in tools(first)
    refute "ledger" in tools(sub)
    refute Map.has_key?(decision["by"], "private")
    assert kind(entries, "private") == []

    assert [%{"to" => "cloud", "model" => "cloud/haiku", "brief" => "which port?", "at" => at, "read" => read}] =
             Cascode.sent(ctx.path)

    assert is_binary(at)
    assert read == [%{"tool" => "read", "arguments" => %{"path" => "notes.txt"}}]
  end

  test "reading a private file in project work makes it private, and it stays so", ctx do
    replies = [read("diary.txt"), to("cloud", "SECRET-7421"), to("cloud", "again"), "Done."]
    {decision, entries, requests} = decide(ctx, replies, @open)

    assert decision["by"]["private"] == true
    assert [%{"from" => "read", "run" => 1}] = kind(entries, "private")
    assert outside(requests) == []
    assert kind(entries, "sent") == []
    assert Enum.all?(requests, &(&1["key"] == "Bearer local-key"))
  end

  test "an automatic memory reminder makes it private; one with nothing, or from open memory, does not", ctx do
    call = [to("cloud", "which port?"), "8120.", "Done."]

    {decision, entries, requests} =
      decide(ctx, call, @open, remind: fn _ -> {:ok, "Anna's number is SECRET"} end)

    assert decision["by"]["private"]
    assert [%{"from" => "remind"}] = kind(entries, "private")
    assert outside(requests) == []

    for own <- [[remind: fn _ -> {:ok, ""} end], [remind: fn _ -> {:ok, "public"} end, open: [:recall]]] do
      File.rm!(ctx.path)
      {decision, entries, requests} = decide(ctx, call, @open, own)
      refute decision["by"]["private"]
      assert kind(entries, "private") == []
      assert [_] = outside(requests)
    end
  end

  test "an error from a private source counts as what it returns", ctx do
    replies = [{"recall", %{"query" => "x"}}, to("cloud", "x"), "Done."]
    recall = fn _ -> raise "no row for SECRET" end
    {decision, _, requests} = decide(ctx, replies, @open, recall: recall)
    assert decision["by"]["private"]
    assert outside(requests) == []
  end

  test "a local sub-agent that read private files makes the conversation private with its report", ctx do
    replies = [to("reader", "the diary"), read("diary.txt"), "It says SECRET-7421.", to("cloud", "SECRET"), "Done."]
    {decision, entries, requests} = decide(ctx, replies, @open)

    assert decision["by"]["private"]
    assert [%{"from" => "read", "run" => sub}] = kind(entries, "private")
    assert [_, %{"private" => false}] = kind(entries, "run")
    assert sub != 1
    assert outside(requests) == []
    assert last(List.last(requests)) =~ "was refused"
  end

  test "a sub-agent in place has the conversation's label, and one outside may not work in place", ctx do
    in_place = %{"reader" => reader(ctx, in_place: true), "cloud" => [description: "c", model: "cloud/haiku"]}
    replies = [to("reader", "the diary"), {"use_tool", %{"name" => "read", "arguments" => %{"path" => "diary.txt"}}}]
    replies = replies ++ ["SECRET-7421.", to("cloud", "x"), "Done."]
    {decision, _, requests} = decide(ctx, replies, @open, delegates: in_place)
    assert decision["by"]["private"]
    assert outside(requests) == []

    # one in place has its parent's model: with a parent outside, it would see the conversation there
    File.rm!(ctx.path)
    own = [model: "cloud/haiku", delegates: Map.take(in_place, ["reader"])]
    {_, _, requests} = decide(ctx, [to("reader", "go"), "Done."], @open, own)
    assert last(List.last(requests)) =~ "would work in this conversation and see it"
  end

  test "a run outside gets no private source, nor does what it starts, on any model", ctx do
    agents = %{"reader" => reader(ctx, model: "local/q")}
    replies = [read("diary.txt"), to("reader", "the diary"), read("diary.txt"), "Nothing.", "Done."]
    {_, entries, requests} = decide(ctx, replies, @open, model: "cloud/haiku", delegates: agents)

    assert length(requests) == 5
    for r <- requests, do: refute("read" in tools(r))
    for r <- requests, do: refute(said(r) =~ "SECRET-7421\\n")
    assert [%{"to" => "system2", "model" => "cloud/haiku"}] = kind(entries, "sent")

    # one with tools of its own may bring something private back, so it is not asked
    File.rm!(ctx.path)
    own = [model: "cloud/haiku", delegates: %{"coder" => [description: "c", backend: {StubBackend, for: [:private]}]}]
    {_, _, [_, second]} = decide(ctx, [to("coder", "x"), "Done."], @open, own)
    assert last(second) =~ "what it reports may be private"
  end

  test "neither `..` nor a symlink leads out of an open folder", ctx do
    File.ln_s!(ctx.mine, Path.join(ctx.public, "link"))
    File.ln_s!(Path.join(ctx.mine, "diary.txt"), Path.join(ctx.public, "file-link"))

    ways = ["../mine/diary.txt", "link/diary.txt", "file-link", Path.join(ctx.mine, "diary.txt"), "skills/../mine"]
    search = {"read", %{"find" => "SECRET-7421"}}
    replies = [to("cloud", "look")] ++ Enum.map(ways, &read/1) ++ [search, "None.", "Done."]
    {_, _, requests} = decide(ctx, replies, @open)

    assert length(outside(requests)) == 7
    for r <- outside(requests), do: refute(said(r) =~ "SECRET-7421\\n")
    assert said(List.last(outside(requests))) =~ "Nothing in . holds it"
  end

  test "a path that begins with the skills folder does not lead to the workspace, nor out of it by a symlink", ctx do
    skills = Path.join(ctx.mine, "skills")
    File.mkdir_p!(skills)
    File.ln_s!(Path.join(ctx.mine, "diary.txt"), Path.join(skills, "link.txt"))

    for path <- ["skills/../diary.txt", "skills/link.txt", "./skills/../diary.txt"] do
      File.rm(ctx.path)
      {_, entries, requests} = decide(ctx, [read(path), to("cloud", "x"), "No."], @open, skills: skills)
      assert kind(entries, "private") != [] or not (Enum.map_join(requests, &said/1) =~ "SECRET"), path
    end
  end

  test "a tool of the catalog is private unless open, and one that sends is called only while nothing is", ctx do
    me = self()

    tool = fn name, for, more ->
      run = fn args -> send(me, {name, args}) && {:ok, "#{name} says SECRET"} end
      Map.merge(%{name: name, description: name, parameters: %{}, example: %{}, for: for, run: run}, Map.new(more))
    end

    catalog = [tool.("web", [:open], sends: true), tool.("mail", [:private], []), tool.("wiki", [:private, :open], [])]
    own = [catalog: catalog, tools: ["web", "mail", "wiki"], delegates: %{}]
    web = {"web", %{"q" => "port"}}

    {decision, entries, requests} =
      decide(ctx, [{"wiki", %{}}, web, {"mail", %{}}, web, "Done."], @open, own)

    assert_received {"web", %{"q" => "port"}}
    refute_received {"web", _}
    assert decision["by"]["private"]
    assert [%{"from" => "mail"}] = kind(entries, "private")
    assert last(List.last(requests)) =~ "web was refused: this conversation is private"
    assert [%{"to" => "web", "brief" => %{"q" => "port"}}] = Cascode.sent(ctx.path)

    File.rm!(ctx.path)
    {_, entries, [_, second]} = decide(ctx, [web, "Done."], @private, own)
    refute_received {"web", _}
    assert last(second) =~ "was refused"
    assert kind(entries, "sent") == []

    # one loaded with find_tools is held the same way
    File.rm!(ctx.path)
    found = [{"find_tools", %{"query" => "web"}}, {"use_tool", %{"name" => "web", "arguments" => %{}}}, "Done."]
    {_, _, requests} = decide(ctx, found, @private, catalog: catalog, delegates: %{})
    refute_received {"web", _}
    assert last(List.last(requests)) =~ "was refused"
  end

  test "a sub-agent with a tool that sends is not called from a private conversation", ctx do
    search = %{name: "web", description: "", parameters: %{}, example: %{}, for: [:open], run: & &1, sends: true}
    agents = %{"researcher" => [description: "r", catalog: [search], tools: ["web"]]}
    {_, _, [_, second]} = decide(ctx, [to("researcher", "news"), "Done."], @private, delegates: agents)
    assert last(second) =~ "researcher was refused"
  end

  test "an agent with tools of its own reports as private unless it is for open tasks only", ctx do
    coder = [description: "c", backend: {StubBackend, for: [:private]}]
    replies = [to("coder", "fix it"), "Fixed.", to("cloud", "x"), "Done."]
    {decision, entries, requests} = decide(ctx, replies, @open, delegates: %{"coder" => coder, "cloud" => cloud(ctx)})

    assert decision["by"]["private"]
    assert [%{"from" => "coder"}] = kind(entries, "private")
    assert outside(requests) == []

    # and one that runs elsewhere is not reached from a private one
    File.rm!(ctx.path)
    away = %{"away" => [description: "a", backend: {StubBackend, for: [:open]}]}
    {_, _, [_, second]} = decide(ctx, [to("away", "x"), "Done."], @private, delegates: away)
    assert last(second) =~ "away was refused"
  end

  test "a recipe with no local model for a sub-agent is refused in the same plain words", ctx do
    recipes = %{
      "local" => ["local"],
      "profile" => "cloud look-ups",
      "classes" => %{
        "talk" => %{"models" => %{"local only" => "local/q", "cloud look-ups" => "local/q"}},
        "look-up" => %{"models" => %{"cloud look-ups" => "cloud/haiku"}}
      }
    }

    own = [recipes: recipes, delegates: %{"cloud" => cloud(ctx, class: "look-up")}]
    input = %{"class" => "talk"}
    {_, _, [_, second]} = decide(ctx, [to("cloud", "x"), "Done."], Map.merge(@private, input), own)
    assert last(second) =~ "cloud was refused"

    File.rm!(ctx.path)
    {_, _, requests} = decide(ctx, [to("cloud", "x"), "8120.", "Done."], Map.merge(@open, input), own)
    assert [_] = outside(requests)
  end

  test "a later run sees nothing of one that turned private, in the ledger or as an earlier exchange", ctx do
    {decision, _, _} = decide(ctx, [read("diary.txt"), "The diary says SECRET."], @open)
    again = %{"text" => "look SECRET", "earlier" => [decision["seq"]], "private" => false}
    replies = [{"ledger", %{"words" => "SECRET"}}, {"ledger", %{"seq" => decision["seq"]}}, "Done."]
    {_, _, requests} = decide(ctx, replies, again, delegates: %{})

    [first | _] = requests = Enum.take(requests, -3)
    assert [_, %{"content" => "look SECRET"}] = first["messages"]
    assert said(List.last(requests)) =~ "No decision matches."
    refute said(List.last(requests)) =~ "The diary says"
  end

  test "with nothing configured there is no label, no new entry and no new source", ctx do
    replies = [read("diary.txt"), "Done."]
    {decision, entries, [first, _]} = decide(ctx, replies, @open, labels: false)
    refute "read" in tools(first)
    refute decision["by"]["private"]
    assert kind(entries, "private") == [] and kind(entries, "sent") == []

    assert_raise ArgumentError, ~r/what is not marked is private/, fn ->
      decide(ctx, ["x"], @open, unmarked: :open)
    end
  end

  ## Reminders from open boards

  # a Graphboard with one public and one private board. An `old` one knows no `visibility`; a `deaf` one does but answers
  # from every board all the same
  defp graphboard(kind) do
    test = self()

    {_, port} =
      Cascode.HTTP.serve(fn request, socket ->
        said =
          case {request.method, request.path} do
            {"GET", "/api/boards"} ->
              for {name, word} <- [{"projects", "public"}, {"talk", "private"}] do
                if kind == :old, do: %{"name" => name}, else: %{"name" => name, "visibility" => word}
              end

            {"POST", "/api/recall"} ->
              body = JSON.decode!(request.body)
              send(test, {:recall, body})
              boards = if kind == :new and body["visibility"], do: body["boards"], else: ["projects", "talk"]
              texts = %{"projects" => "the port is public", "talk" => "SECRET-7421"}
              %{"passages" => for(b <- boards, do: %{"board" => b, "text" => texts[b]})}
          end

        Cascode.HTTP.respond(socket, 200, [], JSON.encode!(said))
      end)

    [url: "http://127.0.0.1:#{port}", board: "talk", boards: ["talk", "projects"]]
  end

  defp reminders(kind) do
    memory = graphboard(kind)
    [remind: Graphboard.remind(memory), remind_open: Graphboard.remind(memory ++ [visibility: ["public"]])]
  end

  test "what is open is reminded from open boards only and stays open; what is private from all", ctx do
    call = [to("cloud", "which port?"), "8120.", "Done."]
    {decision, entries, [first | _] = requests} = decide(ctx, call, @open, reminders(:new))

    assert said(first) =~ "the port is public"
    refute said(first) =~ "SECRET"
    refute decision["by"]["private"]
    assert kind(entries, "private") == []
    assert [_] = outside(requests)
    assert_received {:recall, %{"boards" => ["projects"], "visibility" => ["public"]}}

    File.rm!(ctx.path)
    {_, _, [first, _]} = decide(ctx, [to("cloud", "x"), "No."], @private, reminders(:new))
    assert said(first) =~ "SECRET-7421"
    assert_received {:recall, body}
    refute Map.has_key?(body, "visibility")
  end

  test "a model outside gets the open reminder, and nothing else of memory", ctx do
    {_, _, [first]} = decide(ctx, ["Done."], @open, [model: "cloud/haiku", delegates: %{}] ++ reminders(:new))
    assert said(first) =~ "the port is public"
    refute said(first) =~ "SECRET"
  end

  test "a Graphboard that does not know the word, or does not hold to it, gives nothing", ctx do
    for kind <- [:old, :deaf] do
      File.rm_rf!(ctx.path)
      {decision, _, requests} = decide(ctx, [to("cloud", "x"), "8120.", "Done."], @open, reminders(kind))
      refute Enum.map_join(requests, &said/1) =~ "SECRET", inspect(kind)
      refute decision["by"]["private"]
      assert [_] = outside(requests)
    end

    # the old one is not even asked
    memory = graphboard(:old) ++ [visibility: ["public"]]
    flush()
    assert {:error, _} = Graphboard.recall(memory).("x")
    refute_received {:recall, _}
  end

  test "no board of the words: nothing is asked", _ctx do
    memory = graphboard(:new) ++ [visibility: ["team"]]
    assert Graphboard.remind(memory).("x", []) == {:ok, ""}
    refute_received {:recall, _}
  end

  test ":remind_open is only for labels", ctx do
    assert_raise ArgumentError, ~r/:remind_open needs :labels/, fn ->
      decide(ctx, ["x"], @open, [labels: false] ++ reminders(:new))
    end
  end

  defp flush do
    receive do
      _ -> flush()
    after
      0 -> :ok
    end
  end

  ## A conversation

  defp session(ctx, replies, own \\ [], session_opts \\ []) do
    {gateway, requests} = StubGateway.start(replies, Loop)
    loop = fn -> [ledger_path: ctx.path, tiers: [system2(ctx, gateway, own)]] end
    session = start_supervised!({Session, [loop: loop] ++ session_opts}, id: make_ref(), restart: :temporary)
    {session, requests}
  end

  defp ask(session, text) do
    {:ok, id} = Session.say(session, text)
    Session.await(session, id, 10_000)
  end

  test "only a person marks a conversation, before anything is in it, and a new one is private again", ctx do
    replies = [to("cloud", "one"), "8120.", "Done."]
    {session, requests} = session(ctx, replies, [], input: %{"private" => false})

    # whatever `:input` says, a message is private until its conversation is marked
    ask(session, "hello")
    assert outside(requests.()) == []
    assert Session.label(session) == :private
    assert Session.mark(session) == {:error, :private}

    :ok = Session.new(session)
    assert Session.mark(session) == :ok
    assert Session.label(session) == :open
    :ok = Session.new(session)
    assert Session.label(session) == :private
  end

  test "a restart keeps what was marked and what turned it private", ctx do
    {session, _} = session(ctx, ["Hello."])
    :ok = Session.mark(session)
    ask(session, "hi")
    GenServer.stop(session)

    {session, _} = session(ctx, [read("diary.txt"), "SECRET."])
    assert Session.label(session) == :open
    ask(session, "read the diary")
    assert Session.label(session) == :private
    GenServer.stop(session)

    {session, requests} = session(ctx, [to("cloud", "SECRET"), "No."])
    assert Session.label(session) == :private
    assert Session.mark(session) == {:error, :private}
    ask(session, "look it up")
    assert outside(requests.()) == []
  end

  test "a restart in the middle of a run, after private content came in, leaves it private", ctx do
    {session, requests} = session(ctx, [read("diary.txt"), :hang])
    :ok = Session.mark(session)
    {:ok, _} = Session.say(session, "read the diary")
    wait(fn -> length(requests.()) == 2 end)
    GenServer.stop(session)
    assert entries(ctx) |> kind("decision") == []

    {session, _} = session(ctx, ["Yes."])
    assert Session.label(session) == :private
  end

  test "a new conversation carries nothing of the one before", ctx do
    {session, requests} = session(ctx, [read("diary.txt"), "It says SECRET-7421.", "Hello."])
    ask(session, "read the diary")
    :ok = Session.new(session)
    :ok = Session.mark(session)
    ask(session, "hello")
    refute said(List.last(requests.())) =~ "SECRET"
  end

  test "an event cannot mark itself as project work", ctx do
    {session, requests} = session(ctx, [to("cloud", "x"), "No."])
    :ok = Session.mark(session)
    {:ok, id} = Session.event(session, %{"type" => "alert", "source" => "monitor", "private" => false})
    Session.await(session, id, 10_000)
    assert outside(requests.()) == []
    assert Session.label(session) == :open
  end

  test "without labels there is nothing to mark", ctx do
    {session, _} = session(ctx, ["x"], labels: false)
    assert Session.mark(session) == {:error, :no_labels}
  end

  defp wait(look, left \\ 500) do
    look.() || (left > 0 && Process.sleep(10) && wait(look, left - 1)) || flunk("it did not happen")
  end
end
