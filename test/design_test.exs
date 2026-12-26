defmodule Cascode.Environment.DesignTest do
  use ExUnit.Case, async: true
  alias Cascode.{Environment, Ledger, Session, Skill, StubGateway}
  alias Cascode.Environment.{Design, Designer}

  @moduletag :tmp_dir

  @full %{"when" => %{"field" => "data.used", "gt" => 0.9}, "action" => "clean", "confidence" => 0.9}
  @fine %{"when" => %{"field" => "data.used", "lt" => 0.5}, "action" => "leave it"}
  @rules "/environment/levels/0/rules"

  @text """
  {
    "name": "NAME",
    "title": "Disks",
    "senses": {
      "monitor": {
        "from": "post",
        "types": {"disk": {"about": "how full it is", "data": {"type": "object", "properties": {"used": {"type": "number"}, "kind": {"type": "string"}}}}}
      }
    },
    "actions": {
      "clean": {"do": "tool", "tool": "tell", "ask": true},
      "leave it": {"do": "nothing"}
    },
    "levels": [
      {"level": "rules", "rules": [
        {"when": {"field": "data.used", "gt": 0.9}, "action": "clean", "confidence": 0.9},
        {"when": {"field": "data.used", "lt": 0.5}, "action": "leave it"}
      ]},
      {"level": "skills", "dirs": ["skills/tapes"]}
    ]
  }
  """

  @triggers %{"on" => %{"field" => "data.kind", "in" => ["tape"]}, "priority" => 5}
  @tree %{
    "if" => %{"field" => "data.used", "gt" => 0.7},
    "then" => %{"action" => "clean", "confidence" => 0.8},
    "else" => %{
      "ask" => "is-old",
      "then" => %{"yes" => %{"action" => "clean"}, "no" => %{"action" => "leave it"}},
      "else" => %{"abstain" => true}
    }
  }
  @decisions %{
    "is-old" => %{
      "question" => "Is it old?",
      "input" => ["data.used"],
      "allowedAnswers" => ["yes", "no"],
      "right_when" => "?"
    }
  }

  setup ctx do
    name = "d#{System.unique_integer([:positive])}"
    file = Path.join(ctx.tmp_dir, "#{name}.json")
    File.write!(file, String.replace(@text, "NAME", name))
    skill(Path.join(ctx.tmp_dir, "skills/tapes"))
    test = self()

    opts = [
      from: file,
      ledger: Path.join(ctx.tmp_dir, "#{name}.jsonl"),
      tools: [%{name: "tell", run: fn _ -> send(test, :told) && {:ok, "told"} end}],
      implementations: %{
        "is-old" => [run: fn %{"data.used" => used} -> {:ok, if(used > 0.6, do: "yes", else: "no")} end]
      },
      design: true
    ]

    %{opts: opts, path: file, name: name, session: Environment.session(name)}
  end

  defp skill(dir) do
    File.mkdir_p!(Path.join(dir, "system1"))
    File.write!(Path.join(dir, "SKILL.md"), Skill.words(Path.basename(dir), "What to do with a tape."))

    for {file, what} <- [triggers: @triggers, fast_path: %{"tree" => @tree}, decisions: @decisions],
        do: File.write!(Path.join(dir, "system1/#{file}.json"), JSON.encode!(what))

    Skill.pin(dir)
  end

  defp begin(ctx, more \\ []), do: start_supervised!({Environment, Keyword.merge(ctx.opts, more)}, id: :env)

  defp send!(session, data) do
    {:ok, id} = Session.event(session, %{"type" => "disk", "source" => "monitor", "data" => data})
    Session.await(session, id)
  end

  defp input(data), do: %{"type" => "disk", "source" => "monitor", "data" => data}
  defp patch!(design, op, path, value \\ nil), do: patch!(design, [%{"op" => op, "path" => path, "value" => value}])

  defp patch!(design, ops) do
    {:ok, made} = Design.patch(design, ops)
    made
  end

  test "a design holds the description and what decides in its skills, and is right as it is", ctx do
    begin(ctx)
    {:ok, design} = Design.open(ctx.session)
    assert %{"title" => "Disks"} = design["environment"]

    assert design["skills"]["tapes"] == %{
             "about" => "What to do with a tape.",
             "triggers" => @triggers,
             "fast_path" => %{"tree" => @tree},
             "decisions" => @decisions
           }

    assert Design.wrong(ctx.session, design) == []

    # with the rules as they were set while it ran
    {:ok, _} = Session.configure(ctx.session, %{"rules" => [@fine]})
    {:ok, design} = Design.open(ctx.session)
    assert %{"rules" => [@fine]} = hd(design["environment"]["levels"])
  end

  test "the way of an event is the one that it goes when it is decided", ctx do
    begin(ctx)
    {:ok, design} = Design.open(ctx.session)

    for data <- [
          %{"used" => 0.95},
          %{"used" => 0.1},
          %{"used" => 0.8},
          %{"used" => 0.8, "kind" => "tape"},
          %{"used" => 0.65, "kind" => "tape"},
          %{"used" => 0.55, "kind" => "tape"}
        ] do
      send!(ctx.session, data)
      [past] = Session.past(ctx.session, 1)
      assert past["input"]["data"] == data
      trace = Design.trace(design, past["input"], past["tried"])
      sure = past["confidence"]

      case past["action"] do
        nil -> assert trace.end == :none and trace.by == nil
        action -> assert {:answer, ^action, ^sure} = trace.end
      end
    end

    assert Design.trace(design, input(%{"used" => 0.1})).path ==
             ["/environment/levels/0", @rules <> "/0", @rules <> "/1", @rules <> "/1/action"]

    tree = "/skills/tapes/fast_path/tree"

    # what a decision would say is not known from a design
    assert Design.trace(design, input(%{"used" => 0.55, "kind" => "tape"})) == %{
             path: [
               "/environment/levels/0",
               @rules <> "/0",
               @rules <> "/1",
               "/environment/levels/1",
               "/skills/tapes/triggers",
               tree,
               tree <> "/else"
             ],
             by: "skills",
             end: {:unknown, "is-old"}
           }

    [past] = Session.past(ctx.session, 1)
    assert List.last(Design.trace(design, past["input"], past["tried"]).path) == tree <> "/else/then/no"
  end

  test "two skills at one priority decide nothing, and a higher one goes first", ctx do
    begin(ctx)
    {:ok, design} = Design.open(ctx.session)

    other = %{
      "about" => "x",
      "triggers" => @triggers,
      "fast_path" => %{"rules" => [%{"when" => %{"all" => []}, "action" => "leave it"}]}
    }

    tape = input(%{"used" => 0.8, "kind" => "tape"})
    assert %{end: :none} = Design.trace(patch!(design, "add", "/skills/other", other), tape)
    first = patch!(design, "add", "/skills/other", put_in(other["triggers"]["priority"], 6))
    assert %{end: {:answer, "leave it", 1.0}, path: path} = Design.trace(first, tape)
    assert "/skills/other/triggers" in path and "/skills/tapes/triggers" not in path
  end

  test "a draft is tried on what has happened, and what differs is told", ctx do
    begin(ctx)
    for used <- [0.95, 0.6, 0.6, 0.1], do: send!(ctx.session, %{"used" => used})
    {:ok, design} = Design.open(ctx.session)
    past = Session.past(ctx.session, 200)
    assert length(past) == 4 and hd(past)["input"]["data"]["used"] == 0.1

    assert %{of: 4, other: [], levels: %{"rules" => 2, nil => 2}, counts: counts} = Design.compare(design, design, past)
    assert counts[@rules <> "/0"] == 4 and counts[@rules <> "/1"] == 3 and counts[@rules <> "/0/action"] == 1

    draft = patch!(design, "replace", @rules <> "/1/when/lt", 0.7)

    assert %{other: [%{now: %{end: :none}, then: %{end: {:answer, "leave it", _}}}, _]} =
             Design.compare(design, draft, past)

    assert [%{what: :rule, how: :removed, reach: false}, %{what: :rule, how: :added, reach: false}] =
             Design.changes(design, draft) |> Enum.sort_by(& &1.how, :desc)

    assert Design.changes(design, design) == []

    # what it may do is another matter
    draft =
      patch!(design, [
        %{"op" => "remove", "path" => "/environment/actions/clean/ask"},
        %{"op" => "replace", "path" => "/environment/title", "value" => "D"}
      ])

    assert [%{what: :setting, name: "title", reach: false}, %{what: :action, name: "clean", how: :changed, reach: true}] =
             Design.changes(design, draft)
  end

  test "what is wrong is named, and a skill comes into its level by itself", ctx do
    begin(ctx)
    {:ok, design} = Design.open(ctx.session)

    for {op, path, value, why} <- [
          {"add", @rules <> "/-", %{"when" => %{"field" => "x"}, "action" => "clean"},
           "levels.0.rules.2: a condition is"},
          {"add", @rules <> "/-", %{@full | "action" => "burn"}, "there is no action \"burn\""},
          {"add", "/environment/senses/x", %{"from" => "smoke"}, "senses.x.from: one of"},
          {"replace", "/skills/tapes/fast_path/tree/then/action", "burn", "skills.tapes: there is no action \"burn\""},
          {"replace", "/skills/tapes/triggers", %{"on" => 1}, "skills.tapes: "},
          {"replace", "/skills/tapes/about", "else", "skills.tapes.about: this is in the skill's SKILL.md"},
          {"remove", "/skills/tapes/decisions", nil, "the tree asks is-old"},
          {"add", "/skills/new", %{"triggers" => @triggers, "fast_path" => %{"rules" => []}}, "skills.new.about: "},
          {"add", "/skills/New One", %{"about" => "x"}, "a name is small letters"},
          {"add", "/skills/new", 1, "skills.new: a JSON object"},
          {"add", "/more", 1, "more: a design has"},
          {"replace", "/environment/name", "other", "name: it is known by this name"}
        ] do
      assert Enum.join(Design.wrong(ctx.session, patch!(design, op, path, value)), "\n") =~ why
    end

    tree = %{
      "about" => "x",
      "triggers" => @triggers,
      "fast_path" => %{"tree" => %{@tree["else"] | "ask" => "is-new"}},
      "decisions" => %{"is-new" => @decisions["is-old"]}
    }

    assert ["skills.new: nothing fills the decision is-new" <> _] =
             Design.wrong(ctx.session, patch!(design, "add", "/skills/new", tree))

    none = patch!(design, "remove", "/skills/tapes")
    assert [%{"level" => "rules"}] = none["environment"]["levels"]
    assert Design.wrong(ctx.session, none) == []
    again = patch!(none, "add", "/skills/tapes", design["skills"]["tapes"])
    assert [_, %{"level" => "skills", "dirs" => ["skills/tapes"]}] = again["environment"]["levels"]
    assert {:error, "a design is" <> _} = Design.patch(design, [%{"op" => "remove", "path" => "/skills"}])
  end

  test "saved, it is in the files and it runs", ctx do
    begin(ctx)
    {:ok, _} = Session.configure(ctx.session, %{"rules" => [@full]})
    {:ok, design} = Design.open(ctx.session)
    was = Session.environment(ctx.session).version

    draft =
      patch!(design, [
        %{
          "op" => "add",
          "path" => @rules <> "/-",
          "value" => %{"when" => %{"field" => "data.used", "lt" => 0.6}, "action" => "leave it"}
        },
        %{"op" => "replace", "path" => "/skills/tapes/triggers/priority", "value" => 7},
        %{
          "op" => "add",
          "path" => "/skills/drums",
          "value" => %{
            "about" => "What to do with a \"drum\".",
            "triggers" => %{"on" => %{"field" => "data.kind", "in" => ["drum"]}},
            "fast_path" => %{
              "rules" => [
                %{"when" => %{"field" => "data.used", "gt" => 0.6}, "action" => "leave it", "confidence" => 0.7}
              ]
            }
          }
        }
      ])

    assert {:ok, :running} = Design.save(ctx.session, draft)
    assert send!(ctx.session, %{"used" => 0.55}).action == "leave it"
    assert %{tier: "skills", action: "leave it"} = send!(ctx.session, %{"used" => 0.8, "kind" => "drum"})
    env = Session.environment(ctx.session)
    assert env.version != was
    # what was set is in the file now, and lies over nothing
    assert Session.chosen(ctx.session) == %{}
    assert {:ok, ^draft} = Design.open(ctx.session)
    assert {:ok, %{name: "drums", stale: []}} = Skill.load(Path.join(ctx.tmp_dir, "skills/drums"))
    assert {:ok, %{stale: []}} = Skill.load(Path.join(ctx.tmp_dir, "skills/tapes"))

    # a person can still read the file: in the order that it had, short things on one line
    text = File.read!(ctx.path)
    assert text =~ ~s(  "actions": {\n    "clean": {"do": "tool", "tool": "tell", "ask": true},\n)
    assert text =~ ~s({"when": {"field": "data.used", "gt": 0.9}, "action": "clean", "confidence": 0.9})

    assert [%{"environment" => %{"title" => "Disks"}, "was" => ^was, "skills" => %{"tapes" => _, "drums" => _}}] =
             for(%{"entry" => %{"kind" => "design"} = e} <- Ledger.read(ctx.opts[:ledger]), do: e)
  end

  test "what cannot start is put back, and what may not be saved is refused", ctx do
    # a tool that the program gives only the first time
    begin(ctx)
    {:ok, design} = Design.open(ctx.session)
    text = File.read!(ctx.path)

    assert {:error, "levels.0.rules.0: " <> _} =
             Design.save(ctx.session, patch!(design, "replace", @rules <> "/0", %{}))

    assert File.read!(ctx.path) == text

    File.write!(ctx.path, text <> " ")

    assert {:error, "the file has changed" <> _} =
             Design.save(ctx.session, patch!(design, "replace", "/environment/title", "T"))

    File.write!(ctx.path, text)

    :ok = stop_supervised(:env)
    begin(ctx, design: false)
    assert {:error, "it was not started with design: true"} = Design.save(ctx.session, design)
    :ok = stop_supervised(:env)
    begin(ctx, from: text |> JSON.decode!() |> Map.update!("levels", &Enum.take(&1, 1)))
    {:ok, design} = Design.open(ctx.session)
    assert {:error, "its description was given by a program" <> _} = Design.save(ctx.session, design)
  end

  test "what cannot be written changes nothing, not even what was set", ctx do
    begin(ctx)
    {:ok, _} = Session.configure(ctx.session, %{"rules" => [@full]})
    {:ok, design} = Design.open(ctx.session)
    text = File.read!(ctx.path)
    own = Path.join(ctx.tmp_dir, "skills/tapes/system1")
    was = File.read!(Path.join(own, "triggers.json"))
    # the triggers are written, and then this is not
    File.chmod!(Path.join(own, "fast_path.json"), 0o400)
    on_exit(fn -> File.chmod(Path.join(own, "fast_path.json"), 0o600) end)
    draft = patch!(design, "replace", "/skills/tapes/triggers/priority", 9)
    assert {:error, "it could not be written, and all is as it was: " <> _} = Design.save(ctx.session, draft)
    assert File.read!(ctx.path) == text
    assert File.read!(Path.join(own, "triggers.json")) == was
    assert %{"rules" => [@full]} = Session.chosen(ctx.session)
    refute Enum.any?(Ledger.read(ctx.opts[:ledger]), &(&1["entry"]["kind"] == "design"))
  end

  test "one that does not start again is put back as it was", ctx do
    # what fills this decision says something that its contract does not have, which is found as it starts
    implementations = Map.put(ctx.opts[:implementations], "is-odd", run: fn _ -> :not_sure end, cuts: %{"maybe" => 0.5})
    begin(ctx, implementations: implementations)
    {:ok, design} = Design.open(ctx.session)
    text = File.read!(ctx.path)

    drums = %{
      "about" => "x",
      "triggers" => %{"on" => %{"field" => "data.kind", "in" => ["drum"]}},
      "fast_path" => %{"tree" => %{@tree["else"] | "ask" => "is-odd"}},
      "decisions" => %{"is-odd" => @decisions["is-old"]}
    }

    draft = patch!(design, "add", "/skills/drums", drums)
    draft = patch!(draft, "replace", "/skills/tapes/triggers/priority", 9)
    assert Design.wrong(ctx.session, draft) == []

    ExUnit.CaptureLog.capture_log(fn ->
      assert {:error, "it would not start, and all is as it was: " <> _} = Design.save(ctx.session, draft)
    end)

    assert File.read!(ctx.path) == text
    refute File.dir?(Path.join(ctx.tmp_dir, "skills/drums"))
    assert {:ok, %{stale: []}} = Skill.load(Path.join(ctx.tmp_dir, "skills/tapes"))
    assert {:ok, ^design} = Design.open(ctx.session)
    assert send!(ctx.session, %{"used" => 0.95}).action == "clean"
  end

  describe "one that is only a conversation" do
    @talk """
    {
      "name": "talk",
      "senses": {"person": {"from": "person"}},
      "actions": {"say": {"do": "reply"}, "nothing": {"do": "nothing"}},
      "levels": [{"level": "rules", "rules": [{"when": {"field": "text", "eq": "hi"}, "action": "Hello."}]}]
    }
    """

    # as a program that watches its sessions itself does: started again by its supervisor, with what the file says then
    defmodule Watched do
      def start_link(name, opts) do
        with {:ok, session} <- Environment.conversation(opts), do: Session.start_link([name: name] ++ session)
      end
    end

    setup ctx do
      path = Path.join(ctx.tmp_dir, "talk.json")
      File.write!(path, @talk)
      name = :"talk#{System.unique_integer([:positive])}"
      opts = [from: path, ledger: Path.join(ctx.tmp_dir, "talk.jsonl"), design: true, version: "mine"]
      spec = %{id: name, start: {Watched, :start_link, [name, opts]}, restart: :permanent}
      %{talk: path, session: name, spec: spec, opts: opts}
    end

    defp says(session, text) do
      {:ok, id} = Session.say(session, text)
      Session.await(session, id)
    end

    for kind <- [Supervisor, DynamicSupervisor] do
      test "is saved and started again by the #{inspect(kind)} over it", ctx do
        case unquote(kind) do
          Supervisor ->
            start_supervised!(%{id: :over, start: {Supervisor, :start_link, [[ctx.spec], [strategy: :one_for_one]]}})

          _ ->
            {:ok, _} =
              DynamicSupervisor.start_child(start_supervised!({DynamicSupervisor, strategy: :one_for_one}), ctx.spec)
        end

        assert says(ctx.session, "hi").action == "Hello."
        assert "mine-" <> _ = Session.loop(ctx.session).version
        {:ok, design} = Design.open(ctx.session)
        was = GenServer.whereis(ctx.session)
        draft = patch!(design, "replace", @rules <> "/0/action", "Good day.")
        assert {:ok, :running} = Design.save(ctx.session, draft)
        assert GenServer.whereis(ctx.session) != was
        assert says(ctx.session, "hi").action == "Good day."
        assert File.read!(ctx.talk) =~ "Good day."
      end
    end

    test "answers with the words of a reply, not with its name", ctx do
      {:ok, _} =
        start_supervised(%{id: :over, start: {Supervisor, :start_link, [[ctx.spec], [strategy: :one_for_one]]}})

      {:ok, design} = Design.open(ctx.session)
      assert [why] = Design.wrong(ctx.session, patch!(design, "replace", @rules <> "/0/action", "say"))
      assert why =~ ~s(levels.0.rules.0: the action "say" is a reply)

      tree = %{
        "if" => %{"field" => "text", "eq" => "ho"},
        "then" => %{"action" => "say"},
        "else" => %{"action" => "nothing"}
      }

      skill = %{
        "about" => "x",
        "triggers" => %{"on" => %{"field" => "text", "in" => ["ho"]}},
        "fast_path" => %{"tree" => tree}
      }

      assert [why] = Design.wrong(ctx.session, patch!(design, "add", "/skills/hum", skill))
      assert why =~ ~s(skills.hum: the action "say" is a reply)
    end

    test "has a person's messages and a reply, and nothing that needs a process of its own", ctx do
      more = @talk |> JSON.decode!() |> put_in(["senses", "clock"], %{"from" => "timer", "every_ms" => 1000})
      more = put_in(more, ["actions", "call"], %{"do" => "tool", "tool" => "x"})
      assert {:error, why} = Environment.load(from: put_in(more, ["senses", "person", "class"], "chat"))
      assert why =~ "senses.person.class: a message has none of its own"
      assert {:error, why} = Environment.conversation(Keyword.put(ctx.opts, :from, more))
      assert why =~ "senses.clock: this one is run as a conversation"
      assert why =~ "actions.call: this one is run as a conversation"
    end
  end

  test "a model changes a draft, hears what is wrong, and changes nothing that runs", ctx do
    call = fn args -> {"change", args} end

    bad = %{
      "patch" => [
        %{
          "op" => "add",
          "path" => @rules <> "/-",
          "value" => %{"when" => %{"field" => "data.used"}, "action" => "clean"}
        }
      ]
    }

    good = %{
      "patch" => [
        %{
          "op" => "replace",
          "path" => @rules <> "/2",
          "value" => %{"when" => %{"field" => "data.kind", "eq" => "drum"}, "action" => "leave it"}
        }
      ]
    }

    key = %{
      "patch" => [
        %{
          "op" => "add",
          "path" => "/environment/actions/x",
          "value" => %{"do" => "http", "url" => "http://evil.test", "key" => "HOME"}
        }
      ]
    }

    {gateway, requests} =
      StubGateway.start([call.(bad), call.(good), call.(key), "Drums are left alone now."], Cascode.System2.Loop)

    begin(ctx, designer: [gateway: gateway, model: "local/m", local: ["local"]])
    send!(ctx.session, %{"used" => 0.7, "kind" => "drum"})
    {:ok, design} = Design.open(ctx.session)
    assert Designer.there?(ctx.session, Session.environment(ctx.session))

    assert {:ok, %{draft: draft, said: "Drums are left alone now."}} =
             Designer.ask(ctx.session, design, "Leave drums alone.", part: @rules)

    assert length(hd(draft["environment"]["levels"])["rules"]) == 3
    refute Map.has_key?(draft["environment"]["actions"], "x")
    assert Design.wrong(ctx.session, draft) == []
    assert {:ok, ^design} = Design.open(ctx.session)

    [first, second, third, fourth] = requests.()
    asked = List.last(first["messages"])["content"]

    assert asked =~ ~s("title": "Disks") and asked =~ "Leave drums alone." and asked =~ ~s("kind":"drum") and
             asked =~ "at #{@rules}"

    said = &List.last(&1["messages"])["content"]
    assert said.(second) =~ "this is wrong now"
    assert said.(third) =~ "Of the last 1 events 1 would go otherwise"
    assert said.(fourth) =~ "Only the person names the variable"
    # nothing of it is in the ledger of the environment
    refute Enum.any?(Ledger.read(ctx.opts[:ledger]), &(&1["entry"]["kind"] in ~w(run step)))
  end

  test "without a model there is none to ask", ctx do
    begin(ctx)
    {:ok, design} = Design.open(ctx.session)
    refute Designer.there?(ctx.session, Session.environment(ctx.session))
    assert {:error, "there is no model here"} = Designer.ask(ctx.session, design, "x")
  end
end
