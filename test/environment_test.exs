defmodule Cascode.EnvironmentTest do
  use ExUnit.Case, async: true
  import ExUnit.CaptureLog
  alias Cascode.{Environment, Ledger, Session}

  @moduletag :tmp_dir

  @disk %{
    "about" => "how full a disk is",
    "data" => %{
      "type" => "object",
      "properties" => %{
        "used" => %{"type" => "number", "minimum" => 0, "maximum" => 1},
        "host" => %{"type" => "string", "maxLength" => 40},
        "user" => %{"type" => "string"},
        "kind" => %{"type" => "string", "enum" => ["ssd", "tape"]}
      },
      "required" => ["used"]
    }
  }
  @full %{"when" => %{"field" => "data.used", "gt" => 0.9}, "action" => "clean", "confidence" => 0.9}
  @fine %{"when" => %{"field" => "data.used", "lt" => 0.5}, "action" => "leave it"}

  defp disk(used, more \\ %{}, about \\ %{}),
    do: Map.merge(%{"type" => "disk", "source" => "monitor", "data" => Map.merge(%{"used" => used}, more)}, about)

  # an environment with a source, a tool that tells the test, and two rules
  defp describe(more \\ %{}) do
    Map.merge(
      %{
        "name" => "e#{System.unique_integer([:positive])}",
        "about" => "a disk is watched",
        "senses" => %{"monitor" => %{"from" => "post", "types" => %{"disk" => @disk}}},
        "actions" => %{
          "clean" => %{
            "do" => "tool",
            "tool" => "tell",
            "arguments" => %{"of" => %{"field" => "data.host"}, "by" => "me"}
          },
          "leave it" => %{"do" => "nothing"}
        },
        "levels" => [%{"level" => "cache"}, %{"level" => "rules", "rules" => [@full, @fine]}]
      },
      more
    )
  end

  defp tool(test, answer \\ {:ok, "cleaned"}),
    do: %{
      name: "tell",
      run: fn args -> send(test, {:tool, args}) && if(is_function(answer), do: answer.(), else: answer) end
    }

  defp begin(ctx, map, own \\ []) do
    path = Path.join(ctx.tmp_dir, "ledger.jsonl")
    opts = Keyword.merge([from: map, ledger: path, tools: [tool(self())]], own)
    start_supervised!({Environment, opts}, id: :env)
    {Environment.session(map["name"]), path}
  end

  defp again(ctx, map, own \\ []) do
    :ok = stop_supervised(:env)
    begin(ctx, map, own)
  end

  defp kinds(path, kind), do: for(%{"entry" => %{"kind" => ^kind} = e} <- Ledger.read(path), do: e)
  defp source(more), do: %{"monitor" => Map.merge(%{"from" => "post", "types" => %{"disk" => @disk}}, more)}

  defp until(fun, tries \\ 300) do
    cond do
      got = fun.() -> got
      tries == 0 -> flunk("it never came")
      true -> Process.sleep(10) && until(fun, tries - 1)
    end
  end

  describe "a description" do
    test "is checked, and each place that is wrong is named", ctx do
      key = "sk-this-is-a-key"

      bad = %{
        "name" => "Not OK",
        "colour" => "red",
        "senses" => %{
          "monitor" => %{
            "from" => "post",
            "types" => %{
              "disk" => %{
                "data" => %{
                  "type" => "object",
                  "properties" => %{"used" => %{"type" => "real"}},
                  "required" => ["gone"]
                }
              }
            },
            "forget" => ["data.usr"],
            "limit" => 5
          },
          "ear" => %{"from" => "sound"},
          "site" => %{"from" => "web", "url" => "ftp://example.org"},
          "signed" => %{"from" => "web", "url" => "http://me:secret@example.org"},
          "inbox" => %{"from" => "file", "path" => "/no/such/folder/here"},
          "clock" => %{"from" => "timer"},
          "dawn" => %{"from" => "timer", "at" => "25:00", "days" => ["someday"]}
        },
        "actions" => %{
          "call" => %{"do" => "http", "url" => "http://127.0.0.1:1/", "key" => key},
          "keyed" => %{"do" => "http", "url" => "http://127.0.0.1:1/", "key" => "NO_SUCH_VARIABLE_HERE"},
          "use" => %{"do" => "tool", "tool" => "hammer"},
          "fly" => %{"do" => "fly"}
        },
        "levels" => [
          %{
            "level" => "rules",
            "rules" => [
              %{"when" => %{"field" => "x", "near" => 1}, "action" => "call"},
              %{"when" => %{"field" => "x", "eq" => 1}, "action" => "dance"}
            ]
          }
        ],
        "messages" => "some"
      }

      assert {:error, why} = Environment.load(from: bad, tools: [tool(self())])

      for place <- [
            "colour: there is no such key",
            "name: small letters",
            "senses.monitor.types.disk.data.properties.used.type: one of",
            "senses.monitor.types.disk.data.required: \"gone\"",
            "senses.monitor.forget: \"data.usr\"",
            "senses.monitor.limit:",
            "senses.ear.from: one of",
            "senses.site.url: an http",
            "senses.signed.url: no name or password",
            "senses.inbox.path: there is no folder",
            "senses.clock.every_ms: it is missing",
            "senses.dawn.at: a time of the day",
            "senses.dawn.days: with `at`, some of mon",
            "actions.call.key: the name of an environment variable",
            "actions.keyed.key: the environment variable NO_SUCH_VARIABLE_HERE is not set",
            "actions.use.tool: there is no tool \"hammer\"",
            "actions.fly.do: one of",
            "levels.0.rules.0:",
            "levels.0.rules.1: there is no action \"dance\"",
            "messages is last or each"
          ],
          do: assert(why =~ place, "#{place} is not in\n#{why}")

      # what was written where a key's name belongs may be the key
      refute why =~ key
      refute why =~ "secret"
      Process.flag(:trap_exit, true)
      assert {:error, ^why} = Environment.start_link(from: bad, tools: [tool(self())])

      path = Path.join(ctx.tmp_dir, "e.json")
      File.write!(path, ~s({"name": "x",}))
      assert {:error, why} = Environment.load(from: path)
      assert why =~ "e.json: not JSON: byte 14"
      assert {:error, why} = Environment.load(from: path <> ".none")
      assert why =~ "no such file"
    end

    test "is a file or the same map, and a path in it is from the file's folder", ctx do
      File.mkdir_p!(Path.join(ctx.tmp_dir, "inbox"))

      map =
        describe(%{
          "senses" => %{"inbox" => %{"from" => "file", "path" => "inbox"}},
          "levels" => [],
          "actions" => %{"reply" => %{"do" => "reply"}}
        })

      path = Path.join(ctx.tmp_dir, "e.json")
      File.write!(path, JSON.encode!(map))
      assert {:ok, env} = Environment.load(from: path)
      assert env.senses["inbox"]["path"] == Path.join(ctx.tmp_dir, "inbox")

      assert {:ok, %{version: version}} =
               Environment.load(from: %{map | "senses" => %{"t" => %{"from" => "timer", "every_ms" => 1000}}})

      assert env.version != version
    end

    test "may not follow the folder of its own ledger", ctx do
      map = describe(%{"senses" => %{"inbox" => %{"from" => "file", "path" => ctx.tmp_dir}}, "levels" => []})

      assert {:error, why} =
               Environment.children(from: map, ledger: Path.join(ctx.tmp_dir, "l.jsonl"), tools: [tool(self())])

      assert why =~ "senses.inbox.path: it holds the environment's own ledger"
    end
  end

  test "an event goes down the levels, its action is done, and all of it is in the ledger", ctx do
    {session, path} = begin(ctx, describe())
    {:ok, id} = Session.event(session, disk(0.97, %{"host" => "a"}), posted: true)

    assert %{state: :answered, tier: "rule_match", action: "clean", decision: seq, tried: [_, %{"action" => "clean"}]} =
             Session.await(session, id)

    assert_receive {:tool, %{"of" => "a", "by" => "me"}}, 2_000
    until(fn -> match?(%{did: %{state: :done, result: "cleaned"}}, hd(Session.view(session).turns)) end)

    assert [%{"action" => "clean", "after" => ^seq}] = kinds(path, "action")
    assert [_, %{"after" => ^seq, "chain" => 1, "noted" => "not sensed", "event" => event}] = kinds(path, "event")
    assert %{"type" => "action.done", "subject" => "clean", "data" => %{"result" => "cleaned"}} = event
    [%{"version" => version}] = kinds(path, "decision")
    assert version =~ ~r/^e\d+-[0-9a-f]{12}$/

    # nothing is done of "nothing", and nobody is asked about what was done
    {:ok, id} = Session.event(session, disk(0.1))
    assert %{action: "leave it", did: nil} = Session.await(session, id)
    assert %{waiting: 0, levels: %{"rule_match" => 2}, of: 2, events: minutes} = Session.stats(session)
    assert Enum.sum(minutes) == 2

    # the same after a restart
    turns = Session.view(session).turns
    stats = Session.stats(session)
    {session, _} = again(ctx, describe(%{"name" => "other"}))

    assert Enum.map(Session.view(session).turns, &Map.drop(&1, [:id, :mark])) ==
             Enum.map(turns, &Map.drop(&1, [:id, :mark]))

    assert Map.take(Session.stats(session), [:last, :levels, :of]) == Map.take(stats, [:last, :levels, :of])
    refute_receive {:tool, _}, 100
  end

  test "an event that does not fit is refused with the reason, and is written nowhere", ctx do
    {session, path} =
      begin(ctx, describe(%{"senses" => Map.put(source(%{}), "clock", %{"from" => "timer", "every_ms" => 60_000})}))

    for {event, why} <- [
          {disk("much"), "data.used: not a number"},
          {disk(1.5), "data.used: above 1"},
          {disk(0.5, %{"kind" => "drum"}), "data.kind: not one of \"ssd\", \"tape\""},
          {disk(0.5, %{"host" => String.duplicate("x", 41)}), "data.host: longer than 40"},
          {disk(0.5, %{"colour" => "red"}), "data.colour: not one of its fields"},
          {Map.delete(disk(1), "data"), "data: missing"},
          {%{disk(1) | "data" => %{}}, "data.used: missing"},
          {%{disk(1) | "type" => "smoke"}, "type: from monitor it takes disk"},
          {%{disk(1) | "source" => "stranger"},
           "source: this environment takes no events from it. It takes them from: monitor"},
          {%{"type" => "tick", "source" => "clock"}, "source: this environment takes no events"},
          {disk(1, %{}, %{"private" => false}), "private: not an attribute"},
          {disk(1, %{}, %{"class" => "x"}), "class: not an attribute"},
          {disk(1, %{}, %{"data_base64" => "AAAA"}), "data_base64: pictures, sound"},
          {disk(1, %{"user" => "data:image/png;base64,AAAA"}), "pictures and sound stay out"},
          {disk(1, %{"user" => String.duplicate("x", 70_000)}), "at most 65536 bytes"},
          {disk(1, %{}, %{"time" => "yesterday"}), "time: not a time"}
        ] do
      assert {:error, got} = Session.event(session, event, posted: true)
      assert got =~ why
    end

    assert Ledger.read(path) == []
    assert %{refused: %{count: 15, last: last}} = Session.stats(session)
    assert length(last) == 10
    assert {:error, "there is no person" <> _} = Session.say(session, "hi")
  end

  test "what is to be forgotten is in no line of the ledger, and a digest knows a value again", ctx do
    senses = source(%{"forget" => ["data.user"], "digest" => ["data.host", "subject"]})
    {session, path} = begin(ctx, describe(%{"senses" => senses}))
    event = disk(0.97, %{"user" => "Grace Example", "host" => "host-of-grace"}, %{"subject" => "grace@example.org"})
    {:ok, id} = Session.event(session, event)
    assert %{action: "clean", subject: "digest:" <> _ = who} = Session.await(session, id)
    assert_receive {:tool, %{"of" => "digest:" <> _ = host}}, 2_000
    until(fn -> kinds(path, "event") |> length() == 2 end)
    # a refusal does not hold it either
    {:error, _} = Session.event(session, disk("Grace Example"))
    {:ok, %{"event" => kept}} = Session.preview(session, event)
    assert kept["data"] == %{"used" => 0.97, "host" => host}

    text = File.read!(path) <> inspect(Session.view(session)) <> inspect(Session.stats(session))
    refute text =~ ~r/grace/i

    {session, _} = again(ctx, describe(%{"senses" => senses}))
    {:ok, id} = Session.event(session, event)
    assert %{subject: ^who} = Session.await(session, id)
    # its key is for its owner's eyes, and in none that are shown
    assert Bitwise.band(File.stat!(path <> ".salt").mode, 0o777) == 0o600
    assert Session.environment(session).salt == nil
    refute File.read!(path) =~ ~r/grace/i
  end

  test "an event that is too old is dropped, not acted on, whether it came late or waited long", ctx do
    senses = source(%{"age_ms" => 60_000})
    {session, path} = begin(ctx, describe(%{"senses" => senses}))
    time = DateTime.utc_now() |> DateTime.add(-61) |> DateTime.to_iso8601()
    {:ok, id} = Session.event(session, disk(0.97, %{}, %{"time" => time}))
    assert %{state: :interrupted, why: "too old", decision: nil} = Session.await(session, id)
    assert [%{"event" => 1, "why" => "too old"}] = kinds(path, "dropped")
    assert Session.stats(session).dropped == %{"too old" => 1}
    # one that says it is from tomorrow is as old as it has been here
    time = DateTime.utc_now() |> DateTime.add(86_400) |> DateTime.to_iso8601()
    {:ok, id} = Session.event(session, disk(0.1, %{}, %{"time" => time}))
    assert %{state: :answered} = Session.await(session, id)

    # one that waited through a stop is as old as that
    :ok = stop_supervised(:env)
    late = %{"kind" => "event", "event" => Cascode.Event.new("disk", "monitor", %{"used" => 0.97})}
    write(path, [late], -120)
    {session, _} = begin(ctx, describe(%{"senses" => senses}))
    assert %{state: :interrupted, why: "too old"} = List.last(Session.view(session).turns)
    assert [%{why: "too old"}, %{state: :answered}, _] = Session.view(session).turns
    refute_receive {:tool, _}, 100
  end

  # lines as they would be had they been written so many seconds ago
  defp write(path, entries, seconds) do
    lines = Ledger.read(path)

    {_, new} =
      Enum.reduce(entries, {List.last(lines) || %{"seq" => 0, "hash" => String.duplicate("0", 64)}, []}, fn entry,
                                                                                                            {last, all} ->
        at = DateTime.utc_now() |> DateTime.add(seconds) |> DateTime.to_iso8601()
        entry = if is_map(entry["event"]), do: put_in(entry["event"]["time"], at), else: entry
        line = %{"seq" => last["seq"] + 1, "at" => at, "prev" => last["hash"], "entry" => entry}
        line = Map.put(line, "hash", Ledger.hash(line))
        {line, [Cascode.JSON.encode!(line) <> "\n" | all]}
      end)

    File.write!(path, Enum.reverse(new), [:append])
  end

  test "a flood from one source is refused past its limit, and the others go on", ctx do
    other = %{"from" => "post", "types" => %{"disk" => @disk}}
    senses = %{"limit" => %{"count" => 5, "ms" => 60_000}} |> source() |> Map.put("other", other)
    {session, path} = begin(ctx, describe(%{"senses" => senses}))
    got = for _ <- 1..200, do: Session.event(session, disk(0.1))
    assert Enum.count(got, &match?({:ok, _}, &1)) == 5
    assert {:error, {:too_many, "monitor sent 5 events in 60000 ms"}} = List.last(got)
    assert {:ok, id} = Session.event(session, %{disk(0.1) | "source" => "other"})
    assert %{state: :answered} = Session.await(session, id)
    assert length(kinds(path, "event")) == 6
    assert %{refused: %{count: 195}} = Session.stats(session)
  end

  describe "actions" do
    # each action's event leads to the same action again
    defp loop, do: %{"when" => %{"field" => "type", "eq" => "action.done"}, "action" => "clean"}

    test "that lead to one another stop after so many, and the last is noted", ctx do
      map =
        describe(%{
          "senses" => Map.put(source(%{}), "mine", %{"from" => "actions"}),
          "chain" => 2,
          "levels" => [%{"level" => "rules", "rules" => [@full, loop()]}]
        })

      {session, path} = begin(ctx, map)
      {:ok, _} = Session.event(session, disk(0.97))
      for _ <- 1..3, do: assert_receive({:tool, _}, 2_000)
      refute_receive {:tool, _}, 200
      done = for %{"after" => _} = e <- kinds(path, "event"), do: {e["chain"], e["noted"]}
      assert done == [{1, nil}, {2, nil}, {3, "2 actions led to this one"}]
      # and not after a restart either
      {_, _} = again(ctx, map)
      refute_receive {:tool, _}, 200
    end

    test "are done so often and no more, where the way back leads through the world", ctx do
      map = describe(%{"name" => "round"})
      map = put_in(map["actions"]["clean"]["limit"], %{"count" => 3, "ms" => 60_000})
      session = Environment.session("round")
      # what the tool does comes back as a new event, as another program would send it
      back = %{name: "tell", run: fn _ -> with({:ok, _} <- Session.event(session, disk(0.99)), do: {:ok, "sent"}) end}

      log =
        capture_log(fn ->
          {session, path} = begin(ctx, map, tools: [back])
          {:ok, _} = Session.event(session, disk(0.97))
          # the third may still be ending as the fourth is refused
          results = fn -> for %{"after" => _} = e <- kinds(path, "event"), do: e["event"]["data"]["result"] end
          until(fn -> length(results.()) == 4 end)
          Process.sleep(100)
          assert ["past its limit of 3 in 60.0 s", "sent", "sent", "sent"] = Enum.sort(results.())
          assert length(kinds(path, "action")) == 3
        end)

      assert log =~ "clean, after decision"
    end

    test "that need a yes wait for it, and a no is told", ctx do
      map = put_in(describe()["actions"]["clean"]["ask"], true)
      {session, path} = begin(ctx, map)
      {:ok, id} = Session.event(session, disk(0.97, %{"host" => "a"}))
      %{decision: seq} = Session.await(session, id)
      [call] = until(fn -> with [] <- Session.view(session).asking, do: nil end)
      assert %{tool: "clean", decision: ^seq, run: nil, arguments: arguments} = call
      assert arguments =~ ~s("of":"a")
      # an interruption is about System 2's work, not this
      :ok = Session.interrupt(session)
      refute_receive {:tool, _}, 100
      :ok = Session.answer(session, call.id, true)
      assert_receive {:tool, _}, 2_000

      {:ok, _} = Session.event(session, disk(0.98))
      [call] = until(fn -> with [] <- Session.view(session).asking, do: nil end)

      capture_log(fn ->
        :ok = Session.answer(session, call.id, false, "not today")
        until(fn -> match?(%{did: %{state: :failed, result: "not today"}}, List.last(Session.view(session).turns)) end)
      end)

      refute_receive {:tool, _}, 100
      assert [%{"yes" => true, "decision" => ^seq}, %{"yes" => false}] = kinds(path, "permission")
      # only the first was begun
      assert length(kinds(path, "action")) == 1
    end

    test "are done at most once across a restart in the middle", ctx do
      path = Path.join(ctx.tmp_dir, "ledger.jsonl")
      event = fn -> %{"kind" => "event", "event" => Cascode.Event.new("disk", "monitor", %{"used" => 0.97})} end

      decision = fn seq ->
        %{
          "kind" => "decision",
          "event" => seq,
          "input" => %{},
          "tier" => "rule_match",
          "action" => "clean",
          "confidence" => 0.9
        }
      end

      # an old one that was never begun; one begun and cut off; one decided and not begun; one not decided
      write(path, [event.(), decision.(1)], -3_600)

      write(
        path,
        [
          event.(),
          decision.(3),
          %{"kind" => "action", "action" => "clean", "after" => 4},
          event.(),
          decision.(6),
          event.()
        ],
        -1
      )

      capture_log(fn ->
        {session, _} = begin(ctx, describe())
        assert_receive {:tool, _}, 2_000
        assert_receive {:tool, _}, 2_000
        refute_receive {:tool, _}, 200

        told =
          until(fn ->
            with(
              told when length(told) == 4 <-
                for(%{"after" => n} = e <- kinds(path, "event"), do: {n, e["event"]["data"]["result"]}),
              do: Map.new(told),
              else: (_ -> nil)
            )
          end)

        assert %{2 => "too late" <> _, 4 => "stopped in the middle" <> _, 7 => "cleaned"} = told
        assert Enum.map(Session.view(session).turns, & &1.did.state) == [:failed, :failed, :done, :done]
      end)

      {:ok, _} = Ledger.verify(path)
      {_, _} = again(ctx, describe())
      refute_receive {:tool, _}, 200
    end

    test "that fail or crash are told as such, and the rest goes on", ctx do
      for {answer, result} <- [
            {{:error, "no room"}, "no room"},
            {fn -> raise "secret" end, "the tool raised RuntimeError"},
            {fn -> exit(:boom) end, "it crashed"},
            {:odd, "the tool returned neither"}
          ] do
        capture_log(fn ->
          {session, _} = begin(ctx, describe(), tools: [tool(self(), answer)])
          {:ok, _} = Session.event(session, disk(0.97))

          until(fn ->
            match?(%{did: %{state: :failed, result: ^result <> _}}, List.last(Session.view(session).turns))
          end)

          {:ok, id} = Session.event(session, disk(0.1))
          assert %{state: :answered} = Session.await(session, id)
          stop_supervised(:env)
        end)
      end
    end

    test "call the address in the description, with its key, whatever the event says", ctx do
      test = self()

      {_, port} =
        Cascode.HTTP.serve(fn r, socket ->
          send(test, {:called, r})

          if r.path == "/moved",
            do: Cascode.HTTP.respond(socket, 302, [{"location", "http://127.0.0.1:1/"}], ""),
            else: Cascode.HTTP.respond(socket, 204, [], "")
        end)

      System.put_env("CASCODE_TEST_ACTION_KEY", "k-made-up")
      at = "http://127.0.0.1:#{port}"

      act = %{
        "do" => "http",
        "url" => at <> "/clean",
        "key" => "CASCODE_TEST_ACTION_KEY",
        "body" => %{"host" => %{"field" => "data.host"}, "n" => 1}
      }

      {session, path} =
        begin(
          ctx,
          describe(%{"actions" => %{"clean" => act, "leave it" => %{"do" => "http", "url" => at <> "/moved"}}})
        )

      {:ok, _} = Session.event(session, disk(0.97, %{"host" => "http://elsewhere.example/"}))
      assert_receive {:called, %{method: "POST", path: "/clean", headers: headers, body: body}}, 2_000
      assert headers["authorization"] == "Bearer k-made-up"
      assert JSON.decode!(body) == %{"host" => "http://elsewhere.example/", "n" => 1}
      until(fn -> match?(%{did: %{state: :done, result: "204"}}, hd(Session.view(session).turns)) end)
      refute File.read!(path) =~ "k-made-up"
      refute inspect(Session.environment(session)) =~ "k-made-up"

      capture_log(fn ->
        {:ok, _} = Session.event(session, disk(0.1))
        until(fn -> match?(%{did: %{state: :failed, result: "302"}}, List.last(Session.view(session).turns)) end)
      end)
    end
  end

  test "what would be decided is told without a line in the ledger, an action or a count", ctx do
    {session, path} = begin(ctx, describe(%{"senses" => source(%{"limit" => %{"count" => 1, "ms" => 60_000}})}))
    before = File.read!(path)

    for _ <- 1..3 do
      assert {:ok, about} = Session.preview(session, disk(0.97))

      assert %{
               "decision" => %{"tier" => "rule_match", "action" => "clean", "confidence" => 0.9},
               "action" => %{"do" => "tool"},
               "off" => false
             } = about

      assert [%{"tier" => "exact_cache"} = cache, %{"tier" => "rule_match"}] = about["levels"]
      refute cache["action"]
    end

    assert {:ok, %{"decision" => nil, "action" => nil}} = Session.preview(session, disk(0.7))
    assert {:error, "data.used: not a number"} = Session.preview(session, disk("x"))
    refute_receive {:tool, _}, 50
    assert File.read!(path) == before
    assert Session.view(session).turns == []
    assert {:ok, _} = Session.event(session, disk(0.7))
  end

  test "a model is not asked by a preview, and is told which actions there are", ctx do
    test = self()

    {_, port} =
      Cascode.HTTP.serve(fn r, socket ->
        send(test, {:model, JSON.decode!(r.body)})
        message = %{"role" => "assistant", "content" => ~s({"action": "clean", "confidence": 0.6})}

        reply = %{
          "choices" => [%{"message" => message, "finish_reason" => "stop"}],
          "usage" => %{"prompt_tokens" => 9, "completion_tokens" => 1}
        }

        Cascode.HTTP.respond(socket, 200, [{"content-type", "application/json"}], JSON.encode!(reply))
      end)

    model = %{
      "level" => "model",
      "gateway" => "http://127.0.0.1:#{port}/v1",
      "model" => "local/m",
      "local" => ["local"]
    }

    {session, path} = begin(ctx, describe(%{"levels" => [%{"level" => "rules", "rules" => [@fine]}, model]}))
    assert {:ok, %{"decision" => %{"tier" => "system2", "asked" => false}}} = Session.preview(session, disk(0.7))
    refute_receive {:model, _}, 100
    {:ok, id} = Session.event(session, disk(0.7))
    assert %{tier: "system2", action: "clean"} = Session.await(session, id)
    assert_receive {:model, _}
    assert_receive {:tool, _}, 2_000
    assert [%{"action" => "clean"}] = kinds(path, "action")
  end

  test "settings change while it runs, hold after a restart, and go back to the description", ctx do
    map = describe()
    {session, path} = begin(ctx, map)

    assert %{"senses" => %{"monitor" => %{"on" => true, "age_ms" => nil}}, "rules" => [@full, @fine]} =
             first = Session.settings(session)

    {:ok, _} = Session.configure(session, %{"senses" => %{"monitor" => %{"on" => false}}})
    assert {:error, {:off, "monitor is off"}} = Session.event(session, disk(0.1))
    refute Session.on?(session, "monitor")
    assert {:ok, %{"off" => true}} = Session.preview(session, disk(0.1))
    {:ok, _} = Session.configure(session, %{"senses" => %{"monitor" => %{"on" => true, "age_ms" => 5_000}}})
    # a rule is used from the next event on
    leave = %{"when" => %{"field" => "data.used", "gt" => 0.9}, "action" => "leave it"}
    {:ok, _} = Session.configure(session, %{"rules" => [leave]})
    {:ok, id} = Session.event(session, disk(0.97))
    assert %{action: "leave it"} = Session.await(session, id)

    for {bad, why} <- [
          {%{"rules" => [%{leave | "action" => "dance"}]}, "rules.0: there is no action"},
          {%{"rules" => "x"}, "rules: a list"},
          {%{"senses" => %{"gone" => %{"on" => true}}}, "senses.gone: there is no such source"},
          {%{"senses" => %{"monitor" => %{"forget" => []}}},
           "senses.monitor.forget: this is changed in the description"},
          {%{"senses" => %{"monitor" => %{"limit" => %{"count" => 0, "ms" => 1}}}}, "senses.monitor.limit"},
          {%{"actions" => %{}}, "settings are"}
        ] do
      assert {:error, got} = Session.configure(session, bad)
      assert got =~ why
    end

    # the description has another rule now, and what was set lies over it
    {session, _} = again(ctx, map)

    assert %{
             "rules" => [^leave],
             "senses" => %{"monitor" => %{"on" => true, "age_ms" => 5_000, "limit" => %{"count" => 60}}}
           } = Session.settings(session)

    {:ok, id} = Session.event(session, disk(0.98))
    assert %{action: "leave it"} = Session.await(session, id)
    assert Session.chosen(session) |> Map.keys() == ["rules", "senses"]

    {:ok, %{"rules" => [@full, @fine], "senses" => %{"monitor" => %{"age_ms" => 5_000}}}} =
      Session.reset(session, ["rules"])

    {:ok, ^first} = Session.reset(session)
    {session, _} = again(ctx, map)
    assert Session.settings(session) == first
    assert Session.chosen(session) == %{}
    assert {:ok, _} = Ledger.verify(path)

    # a source that is gone from the description takes only its own settings with it
    {:ok, _} = Session.configure(session, %{"senses" => %{"monitor" => %{"on" => false}}, "rules" => [leave]})
    types = %{"disk" => @disk}

    log =
      capture_log(fn -> assert again(ctx, %{map | "senses" => %{"new" => %{"from" => "post", "types" => types}}}) end)

    assert log =~ "the setting senses from before"
    assert %{"rules" => [^leave], "senses" => %{"new" => %{"on" => true}}} = Session.settings(session)
  end

  test "several run beside each other, and one with a person is a chat", ctx do
    hours = %{
      "when" => %{"field" => "text", "matches" => "(?i)hours"},
      "action" => "From 9 to 17.",
      "confidence" => 1.0
    }

    chat = %{
      "name" => "desk#{System.unique_integer([:positive])}",
      "senses" => %{"person" => %{"from" => "person"}},
      "levels" => [%{"level" => "rules", "rules" => [hours]}]
    }

    {session, _} = begin(ctx, describe())
    start_supervised!({Environment, from: chat, ledger: Path.join(ctx.tmp_dir, "chat.jsonl")}, id: :chat)
    desk = Environment.session(chat["name"])
    {:ok, id} = Session.say(desk, "What are your hours?")
    assert %{state: :answered, reply: "From 9 to 17.", did: nil} = Session.await(desk, id)

    assert {:ok, %{"decision" => %{"action" => "From 9 to 17."}, "action" => %{"do" => "reply"}}} =
             Session.preview(desk, %{"type" => "message", "source" => "person", "data" => %{"text" => "hours?"}})

    assert Session.view(session).turns == []
    assert [_] = Session.view(desk).turns

    # one that crashes comes back alone, with its processes
    pid = GenServer.whereis(session)

    ExUnit.CaptureLog.capture_log(fn ->
      Process.exit(pid, :kill)
      until(fn -> (new = GenServer.whereis(session)) && new != pid end)

      {:ok, _} =
        until(fn ->
          try do
            Session.event(session, disk(0.97))
          catch
            :exit, _ -> nil
          end
        end)

      assert_receive {:tool, _}, 5_000
    end)

    assert [_] = Session.view(desk).turns
  end
end
