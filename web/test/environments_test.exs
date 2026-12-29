defmodule CascodeWeb.EnvironmentsTest do
  use ExUnit.Case, async: false
  import Phoenix.ConnTest
  import Phoenix.LiveViewTest
  alias Cascode.{Environment, Session}

  @endpoint CascodeWeb.Endpoint
  @password "a-test-password"
  @moduletag :tmp_dir

  @watch %{
    "name" => "watch",
    "title" => "A <disk> watched",
    "about" => "says when a disk is full",
    "senses" => %{
      "monitor" => %{
        "from" => "post",
        "forget" => ["data.user"],
        "types" => %{
          "disk" => %{
            "about" => "how full it is",
            "data" => %{
              "type" => "object",
              "required" => ["used"],
              "properties" => %{
                "used" => %{"type" => "number", "minimum" => 0, "maximum" => 1},
                "kind" => %{"type" => "string", "enum" => ["system", "backup"]},
                "old" => %{"type" => "boolean"},
                "at" => %{"type" => "object", "properties" => %{"room" => %{"type" => "string"}}},
                "tags" => %{"type" => "array", "items" => %{"type" => "string"}},
                "user" => %{"type" => "string"}
              }
            }
          },
          "note" => %{"about" => "anything"}
        }
      },
      "clock" => %{"from" => "timer", "every_ms" => 60_000}
    },
    "actions" => %{
      "clean" => %{"do" => "tool", "tool" => "tell", "ask" => true},
      "leave it" => %{"do" => "nothing"}
    },
    "levels" => [
      %{"level" => "cache"},
      %{
        "level" => "rules",
        "rules" => [
          %{"when" => %{"field" => "data.used", "gt" => 0.9}, "action" => "clean", "confidence" => 0.9},
          %{"when" => %{"field" => "data.used", "lt" => 0.5}, "action" => "leave it"}
        ]
      }
    ]
  }
  @desk %{
    "name" => "desk",
    "title" => "Desk",
    "about" => "a chat",
    "senses" => %{"person" => %{"from" => "person"}},
    "levels" => [
      %{
        "level" => "rules",
        "rules" => [%{"when" => %{"field" => "text", "matches" => "(?i)hours"}, "action" => "From 9 to 17."}]
      }
    ]
  }

  setup ctx do
    test = self()
    tell = %{name: "tell", run: fn _ -> send(test, :cleaned) && {:ok, "cleaned"} end}
    watch = [from: @watch, ledger: Path.join(ctx.tmp_dir, "watch.jsonl"), tools: [tell]]
    start_supervised!({Environment, watch}, id: :watch)
    start_supervised!({Environment, from: @desk, ledger: Path.join(ctx.tmp_dir, "desk.jsonl")}, id: :desk)
    start_supervised!({CascodeWeb, environments: ["desk", "watch"], password: @password, port: 0})
    %{watch: Environment.session("watch"), desk: Environment.session("desk"), ledger: watch[:ledger]}
  end

  defp auth,
    do: Plug.Conn.put_req_header(build_conn(), "authorization", Plug.BasicAuth.encode_basic_auth("me", @password))

  defp open(path) do
    {:ok, view, _} = live(auth(), path)
    view
  end

  defp api(path, body),
    do: auth() |> Plug.Conn.put_req_header("content-type", "application/json") |> post(path, JSON.encode!(body))

  defp json(conn), do: JSON.decode!(conn.resp_body)

  defp shows(view, text, tries \\ 400) do
    cond do
      render(view) =~ text -> :ok
      tries == 0 -> flunk("never showed #{inspect(text)} in #{render(view)}")
      true -> Process.sleep(10) && shows(view, text, tries - 1)
    end
  end

  test "the first page is the chat of the session's own environment, which leads to its other pages", ctx do
    :ok = stop_supervised(CascodeWeb)
    desk = Environment.session("desk")
    start_supervised!({CascodeWeb, session: desk, environments: ["watch", "desk"], password: @password, port: 0})
    assert redirected_to(get(auth(), "/")) == "/environments/desk/chat"
    assert has_element?(open("/environments/desk/chat"), "nav a[href='/environments/desk/design']")
    # those of the session alone are still there
    assert html_response(get(auth(), "/decisions"), 200)
    assert ctx.watch
  end

  test "the first page is the list of environments, and none is shown without the password", ctx do
    for path <- ["/", "/environments", "/environments/watch", "/environments/desk/chat"],
        do: assert(get(build_conn(), path).status == 401)

    assert redirected_to(get(auth(), "/")) == "/environments"
    assert redirected_to(get(auth(), "/decisions")) == "/environments"

    {:ok, id} = Session.event(ctx.watch, %{"type" => "disk", "source" => "monitor", "data" => %{"used" => 0.1}})
    Session.await(ctx.watch, id)
    view = open("/environments")
    html = render(view)
    assert html =~ "2 described, 2 running" and html =~ "says when a disk is full"
    assert html =~ "A &lt;disk&gt; watched"
    # one with a person in it opens on its chat
    assert has_element?(view, ~s(#environment-desk h2 a[href="/environments/desk/chat"]))
    assert has_element?(view, ~s(#environment-watch h2 a[href="/environments/watch"]))
    assert has_element?(view, "#environment-watch .shares", "100%")
    assert has_element?(view, ~s(#environment-watch a[href="/environments/watch"]), "Environment")
    assert html =~ "what an assistant or watcher senses, may do, and who decides"
    refute html =~ ~r/ style=| on[a-z]+=/

    # one that is down is said to be, and the other goes on
    assert get(build_conn(), "/health").status == 200
    stop_supervised!(:watch)
    assert get(build_conn(), "/health").status == 503
    send(view.pid, :look)
    shows(view, "Not answering")
    assert render(view) =~ "2 described, 1 running"
    assert render(open("/environments/watch")) =~ "not answering"
    assert {:error, {:redirect, %{to: "/environments"}}} = live(auth(), "/environments/nothing")
  end

  test "the chat of an environment works as the chat always did, and has the way to its other pages", ctx do
    view = open("/environments/desk/chat")
    view |> form("#say", text: "Your hours?") |> render_submit()
    shows(view, "From 9 to 17.")

    for path <- ["/environments", "/environments/desk", "/environments/desk/decisions"],
        do: assert(has_element?(view, ~s(nav a[href="#{path}"])))

    assert render(open("/environments/desk/decisions")) =~ "Your hours?"
    assert render(open("/environments/desk")) =~ "From 9 to 17."
    assert render(open("/environments/desk/runs/7")) =~ "Back to the chat"
    assert [_] = Session.view(ctx.desk).turns
    refute has_element?(open("/environments/watch"), "nav a", "Chat")
  end

  test "events come as they happen, with what was decided, by which level, and what was done", ctx do
    view = open("/environments/watch")
    assert render(view) =~ "None yet"

    {:ok, _} =
      Session.event(ctx.watch, %{
        "type" => "disk",
        "source" => "monitor",
        "data" => %{"used" => 0.97, "user" => "Robin Example"}
      })

    shows(view, "It wants to do <strong>clean</strong>")
    shows(view, "waits for your yes")
    assert has_element?(view, "#events li", "disk from monitor")
    assert has_element?(view, "#events li .note", "used 0.97")
    assert has_element?(view, "#events li .tag", "rules")
    refute render(view) =~ "Robin"
    view |> element("button", "Allow") |> render_click()
    assert_receive :cleaned, 2_000
    shows(view, "done (cleaned)")
    assert has_element?(view, ".said li", "does not know")
  end

  test "an event is tried without a trace, and sent when that is asked for", ctx do
    view = open("/environments/watch")
    before = File.read!(ctx.ledger)
    # the first of the types, sorted by their names
    pick = "0"
    form = &form(view, "#try-form", %{"pick" => pick, "field" => &1})

    ask = fn filled ->
      form.(filled) |> render_submit(%{"how" => "ask"})
      render_async(view)
      view |> element("#tried") |> render()
    end

    html =
      ask.(%{
        "data.used" => "0.95",
        "data.kind" => ~s("backup"),
        "data.old" => "true",
        "data.at.room" => "b1",
        "data.tags" => ~s(["x"]),
        "data.user" => "Robin Example"
      })

    assert html =~ "The level rules would answer: clean (90%). Once you say yes: the tool tell."
    kept = view |> element("#kept pre") |> render() |> String.replace("&quot;", ~s("))

    for part <- [~s("used": 0.95), ~s("kind": "backup"), ~s("old": true), ~s("room": "b1"), ~s("x")],
        do: assert(kept =~ part)

    refute kept =~ "Robin"
    assert ask.(%{"data.used" => "0.7"}) =~ "No level would answer"
    assert ask.(%{"data.used" => "0.1"}) =~ "Nothing would be done"
    assert ask.(%{"data.used" => ""}) =~ "It is not taken. data.used: missing"
    assert ask.(%{"data.used" => "0.1", "data.tags" => "x, y"}) =~ "data.tags: not an array"
    assert File.read!(ctx.ledger) == before
    assert Session.stats(ctx.watch).waiting == 0

    form.(%{"data.used" => "0.1", "data.tags" => ""}) |> render_submit(%{"how" => "send"})
    shows(view, "Sent.")
    shows(view, "leave it")
    assert [%{action: "leave it"}] = Session.view(ctx.watch).turns

    # another type has other fields
    view |> element("#try-form") |> render_change(%{"pick" => "1"})
    refute has_element?(view, ~s([name="field[data.used]"]))
    assert has_element?(view, ~s(textarea[name="field[data]"]))
  end

  defp pick(view, part), do: view |> element(~s(.parts button[phx-value-part="#{part}"])) |> render_click()
  defp back(view), do: view |> element("#part .back") |> render_click()

  test "the parts are on a map, and one that is picked says what it is and is set there", ctx do
    view = open("/environments/watch")
    refute has_element?(view, "#changed")
    [data] = view |> element("#map") |> render() |> LazyHTML.from_fragment() |> LazyHTML.attribute("data-map")
    map = JSON.decode!(data)
    assert "sense:monitor" in Enum.map(map["parts"], & &1["id"])
    assert %{"from" => "level:rules", "to" => "action:clean"} in map["links"]
    assert %{"from" => "level:cache", "to" => "level:rules", "loose" => true} in map["links"]
    # what may happen without leaving the page: a click on the map is the same event as a button's
    render_hook(view, "part", %{"part" => "sense:monitor"})
    assert has_element?(view, "#part h2", "monitor")
    render_hook(view, "part", %{"part" => "no such part"})
    assert has_element?(view, ".parts button", "clean")

    pick(view, "sense:monitor")
    assert has_element?(view, "#part code", "data.user")
    set = %{"source" => "monitor", "count" => "5", "seconds" => "1.5", "age" => "20"}
    assert has_element?(view, "#part input[name=on][checked]")
    # unticked, a box is not sent
    render_submit(view, "sense", set)

    assert %{"on" => false, "limit" => %{"count" => 5, "ms" => 1500}, "age_ms" => 20_000} =
             Session.settings(ctx.watch)["senses"]["monitor"]

    shows(view, "Saved")
    assert view |> element("#map") |> render() =~ "&quot;off&quot;:true"
    render_submit(view, "sense", %{set | "count" => "many"})
    assert has_element?(view, "#part .bad", "are numbers")
    render_submit(view, "sense", %{set | "count" => "0"})
    assert has_element?(view, "#part .bad", "senses.monitor.limit")

    back(view)
    pick(view, "level:rules")
    rules = &(view |> element("#rules form") |> render_submit(%{"value" => &1}))
    rules.("{")
    assert has_element?(view, "#rules .bad", "not JSON")
    rules.(~s([{"when": {"field": "data.used", "gt": 0}, "action": "erase"}]))
    assert has_element?(view, "#rules .bad", "there is no action")
    rules.(~s([{"when": {"field": "data.used", "gt": 0}, "action": "leave it"}]))
    assert has_element?(view, "#part li", "data.used is above 0")
    assert has_element?(view, "#changed", "rules")

    view |> element("#changed button[phx-value-name=rules]") |> render_click()
    assert Session.settings(ctx.watch)["rules"] == hd(tl(@watch["levels"]))["rules"]
    view |> element("#changed button[phx-value-name=senses]") |> render_click()
    refute has_element?(view, "#changed")

    # an action has nothing in it to press or fill in
    back(view)
    pick(view, "action:clean")
    assert has_element?(view, "#part dd", "the tool tell") and has_element?(view, "#part dd", "waits for it")
    refute has_element?(view, "#part :is(input, select, textarea, form)")
    assert {:error, _} = Session.configure(ctx.watch, %{"actions" => %{}})
  end

  test "what an event went through lights up", ctx do
    view = open("/environments/watch")
    {:ok, _} = Session.event(ctx.watch, %{"type" => "disk", "source" => "monitor", "data" => %{"used" => 0.1}})

    assert_push_event(
      view,
      "cascode-map",
      %{map: "map", live: ["sense:monitor", "level:cache", "level:rules", "action:leave it"]},
      2_000
    )
  end

  test "the agent and its helpers are parts too, and how they work is set there", ctx do
    model = %{
      "level" => "model",
      "gateway" => "http://127.0.0.1:1/v1",
      "model" => "local/m",
      "local" => ["local"],
      "prompt" => "You are <one>.",
      "tools" => ["read", "delegate"],
      "files" => %{"path" => ctx.tmp_dir},
      "memory" => %{"from" => "graph", "url" => "http://127.0.0.1:2", "board" => "talk", "remind" => 0},
      "agents" => %{
        "reader" => %{
          "about" => "reads much",
          "in_place" => true,
          "tools" => ["read"],
          "files" => %{"path" => ctx.tmp_dir}
        }
      }
    }

    map = %{@desk | "name" => "agent", "levels" => [model]}
    start_supervised!({Environment, from: map, ledger: Path.join(ctx.tmp_dir, "agent.jsonl")}, id: :agent)
    session = Environment.session("agent")
    :ok = stop_supervised(CascodeWeb)
    start_supervised!({CascodeWeb, environments: ["agent"], password: @password, port: 0})
    view = open("/environments/agent")

    for part <- ["memory", "files", "agent:reader"],
        do: assert(has_element?(view, ~s(.parts button[phx-value-part="#{part}"])))

    pick(view, "memory")
    assert has_element?(view, "#part dd", "talk")
    back(view)
    pick(view, "level:model")
    form = element(view, "#agent-form-")
    assert render(form) =~ "You are &lt;one&gt;."
    render_submit(form, %{"steps" => "7", "time_ms" => "1.5"})
    assert %{"steps" => 7, "time_ms" => 1500, "prompt" => "You are <one>."} = Session.settings(session)["agent"]
    # only what was changed is set
    assert Session.chosen(session) == %{"agent" => %{"steps" => 7, "time_ms" => 1500}}
    render_submit(form, %{"steps" => "x"})
    assert has_element?(view, "#part .bad", "numbers")
    back(view)
    pick(view, "agent:reader")
    refute has_element?(view, "#part input[name=thinking]")
    render_submit(view, "agent", %{"name" => "reader", "prompt" => "Read.\r\nWell."})
    assert %{"on" => false, "prompt" => "Read.\nWell."} = Session.settings(session)["agent"]["agents"]["reader"]
    assert has_element?(view, "#changed", "agent")
  end

  describe "the design" do
    setup ctx do
      file = Path.join(ctx.tmp_dir, "watch.json")
      File.write!(file, JSON.encode!(@watch))
      dir = Path.join(ctx.tmp_dir, "skills/night")
      File.mkdir_p!(Path.join(dir, "cascade"))
      File.write!(Path.join(dir, "SKILL.md"), Cascode.Skill.words("night", "What to do at night."))
      File.write!(Path.join(dir, "cascade/triggers.json"), ~s({"on": {"field": "type", "in": ["note"]}}))

      tree =
        ~s({"tree": {"if": {"field": "data.late", "eq": true}, "then": {"action": "leave it"}, "else": {"abstain": true}}})

      File.write!(Path.join(dir, "cascade/fast_path.json"), tree)
      Cascode.Skill.pin(dir)
      watch = Map.update!(@watch, "levels", &(&1 ++ [%{"level" => "skills", "dirs" => ["skills/night"]}]))
      File.write!(file, JSON.encode!(watch))
      :ok = stop_supervised(:watch)
      tell = %{name: "tell", run: fn _ -> {:ok, "cleaned"} end}
      start_supervised!({Environment, from: file, ledger: ctx.ledger, tools: [tell], design: true}, id: :watch)
      %{path: file}
    end

    defp boxes(view) do
      [_, json] = Regex.run(~r/data-map="([^"]*)"/, view |> element("#cascade") |> render())

      json
      |> String.replace("&quot;", "\"")
      |> String.replace("&gt;", ">")
      |> String.replace("&amp;", "&")
      |> JSON.decode!()
    end

    defp rule(i), do: "/environment/levels/1/rules/#{i}"
    defp choose(view, id), do: view |> element("#cascade") |> render_hook("part", %{"part" => id})

    test "is a map of each rule and each step of a skill, with how many events went there", ctx do
      for used <- [0.95, 0.1, 0.2] do
        {:ok, id} = Session.event(ctx.watch, %{"type" => "disk", "source" => "monitor", "data" => %{"used" => used}})
        Session.await(ctx.watch, id)
      end

      view = open("/environments/watch/design")
      map = boxes(view)
      box = fn id -> Enum.find(map["parts"], &(&1["id"] == id)) end
      assert %{"title" => "data.used is above 0.9", "count" => 3} = box.(rule(0))
      assert %{"title" => "clean", "about" => "90% sure", "count" => 1} = box.(rule(0) <> "/action")
      assert %{"count" => 2} = box.(rule(1))
      assert %{"title" => "night", "about" => "type is note"} = box.("/skills/night/triggers")
      assert %{"title" => "Goes on to the next level"} = box.("/skills/night/fast_path/tree/else")
      assert box.("/environment/senses/monitor") && box.("/environment/actions/clean")
      assert Enum.any?(map["links"], &(&1["from"] == rule(0) and &1["to"] == rule(1) and &1["text"] == "no"))
      refute has_element?(view, "#draft")

      # the way of one that happened
      view |> element("#past li:first-child button") |> render_click()
      lit = for %{"id" => id, "mark" => "on"} <- boxes(view)["parts"], do: id
      assert lit == [rule(0), rule(1), rule(1) <> "/action"]
      refute render(view) =~ ~r/ style=| on[a-z]+=/
    end

    test "a rule is changed, tried on what has happened, taken back, and saved", ctx do
      {:ok, id} = Session.event(ctx.watch, %{"type" => "disk", "source" => "monitor", "data" => %{"used" => 0.6}})
      Session.await(ctx.watch, id)
      view = open("/environments/watch/design")
      choose(view, rule(1))
      form = "#part form[phx-submit=set]"
      html = view |> form(form, %{"rows" => %{"0" => %{"value" => "0.7"}}, "sure" => "80"}) |> render_submit()
      assert html =~ "The last event would go otherwise"
      assert html =~ "New: the rule data.used is below 0.7 → leave it"
      assert %{"mark" => "warn"} = Enum.find(boxes(view)["parts"], &(&1["id"] == rule(1)))
      # nothing runs with it yet
      assert [%{"rules" => [_, %{"when" => %{"lt" => 0.5}}]}] =
               for(%{"level" => "rules"} = l <- Session.environment(ctx.watch).levels, do: l)

      view |> element("#draft button", "Undo") |> render_click()
      refute has_element?(view, "#save")
      view |> form(form, %{"rows" => %{"0" => %{"value" => "0.7"}}, "sure" => "80"}) |> render_submit()
      view |> form("#save") |> render_submit()
      shows(view, "Saved. It runs with it now.")

      assert [_, %{"rules" => [_, %{"when" => %{"lt" => 0.7}, "confidence" => 0.8}]}, _] =
               JSON.decode!(File.read!(ctx.path))["levels"]

      {:ok, id} = Session.event(ctx.watch, %{"type" => "disk", "source" => "monitor", "data" => %{"used" => 0.6}})
      assert Session.await(ctx.watch, id).action == "leave it"
      shows(view, "connected")
    end

    test "rules and steps are added, moved and taken out; what is wrong is said and not saved" do
      view = open("/environments/watch/design")
      choose(view, rule(0))
      view |> element("#part button", "Down") |> render_click()
      assert Enum.find(boxes(view)["parts"], &(&1["id"] == rule(1)))["title"] == "data.used is above 0.9"
      view |> element("#part button", "Add one before it") |> render_click()
      assert has_element?(view, "#draft", "It cannot run yet")
      refute has_element?(view, "#save")
      view |> element("#part button", "Take it out") |> render_click()
      refute has_element?(view, "#draft", "It cannot run yet")

      choose(view, "/skills/night/fast_path/tree/else")
      view |> element("#part button", "Ask something before it") |> render_click()

      view
      |> form("#part form[phx-submit=set]", %{
        "rows" => %{"0" => %{"field" => "subject", "op" => "in", "value" => "a, b"}}
      })
      |> render_submit()

      assert Enum.find(boxes(view)["parts"], &(&1["id"] == "/skills/night/fast_path/tree/else"))["title"] ==
               "subject is one of a, b"

      view |> form("#part form[phx-submit=json]", %{"value" => "{"}) |> render_submit()
      assert has_element?(view, "#draft", "this is not JSON")
      view |> element("#part button", "Take it out, go on as for no") |> render_click()

      view |> element("#part button", "All parts") |> render_click()
      view |> form("#add-skill", %{"name" => "day"}) |> render_submit()
      assert has_element?(view, "#draft", "skills.day.about")
      view |> form("#about-day", %{"value" => "What to do by day."}) |> render_submit()
      refute has_element?(view, "#draft", "skills.day.about")
      view |> element("#draft button", "Back to what runs") |> render_click()
      refute has_element?(view, "#draft", "New:")
    end

    test "what it may do is only changed after a word on that, and only where it was allowed", ctx do
      view = open("/environments/watch/design")
      choose(view, "/environment/actions/clean")
      view |> form("#part form[phx-submit=json]", %{"value" => ~s({"do": "tool", "tool": "tell"})}) |> render_submit()
      assert has_element?(view, "#draft li.reach", "the action clean (tool tell)")
      view |> form("#save") |> render_submit()
      assert has_element?(view, "#draft", "say first that it may")
      assert JSON.decode!(File.read!(ctx.path))["actions"]["clean"]["ask"] == true
      view |> form("#save", %{"let" => "true"}) |> render_submit()
      shows(view, "Saved. It runs with it now.")
      refute JSON.decode!(File.read!(ctx.path))["actions"]["clean"]["ask"]

      # the other was given by the program, so there is only its text
      view = open("/environments/desk/design")
      choose(view, "/environment/levels/0")
      view |> element("#part button", "Add a rule at the end") |> render_click()
      choose(view, "/environment/levels/0/rules/1")
      view |> form("#part form[phx-submit=set]", %{"action" => "Hello."}) |> render_submit()
      refute has_element?(view, "#save")
      assert has_element?(view, "#draft", "It cannot be saved here: its description was given by a program")
      assert has_element?(view, "#text pre", "Hello.")
      assert has_element?(view, "#ask", "There is no model here to ask")
    end
  end

  test "what draws the map is served where the other files are" do
    for file <- ["map.js", "g6/g6-5.1.1.min.js", "g6/LICENSE"],
        do: assert(get(auth(), "/environments/assets/" <> file).status == 200)
  end

  test "the API is there for each environment, and takes only what another program may send", ctx do
    at = "/api/environments/watch"
    event = %{"type" => "disk", "source" => "monitor", "data" => %{"used" => 0.1}}
    assert %{"state" => "answered", "action" => "leave it"} = json(api(at <> "/event", %{event: event, wait: true}))

    assert %{"decision" => %{"action" => "clean"}} =
             json(api(at <> "/preview", %{event: put_in(event["data"]["used"], 0.95)}))

    assert %{"of" => 1, "levels" => %{"rule_match" => 1}} = json(get(auth(), at <> "/stats"))
    assert %{"turns" => []} = json(get(auth(), "/api/environments/desk/view"))

    for {path, body, status} <- [
          {at <> "/event", %{event: %{event | "source" => "clock", "type" => "tick"}}, 400},
          {at <> "/event", %{event: put_in(event["data"]["used"], 7)}, 400},
          {at <> "/preview", %{event: put_in(event["data"]["used"], 7)}, 400},
          {at <> "/say", %{text: "hi"}, 400},
          {at <> "/reset", %{names: 1}, 400},
          {"/api/environments/none/event", %{event: event}, 404},
          {"/api/event", %{event: event}, 404}
        ] do
      conn = api(path, body)
      assert {path, conn.status} == {path, status}
      assert %{"message" => _} = json(conn)
    end

    assert api(at <> "/settings", %{senses: %{monitor: %{on: false}}}).status == 200
    assert api(at <> "/event", %{event: event}).status == 409
    assert %{"senses" => %{"monitor" => %{"on" => true}}} = json(api(at <> "/reset", %{}))
    assert post(build_conn(), at <> "/event", %{}).status == 401
    assert Session.on?(ctx.watch, "monitor")
  end

  test "the two examples are right as they are, but for their addresses" do
    for name <- ["assistant", "watch"] do
      assert {:ok, %{name: ^name}} =
               Environment.load(from: Path.expand("../examples/environments/#{name}.json", __DIR__))
    end
  end

  test "the example of a project manager is a description that holds" do
    for name <- ~w(PROJECTS_GRAPH_KEY PROJECTS_MODEL_KEY) do
      System.put_env(name, "made-up")
      on_exit(fn -> System.delete_env(name) end)
    end

    assert {:ok, env} = Cascode.Environment.load(from: "examples/environments/project-manager.json")
    assert Enum.sort(Map.keys(env.senses)) == ~w(morning person projects)
  end

  test "the page Today: what waits elsewhere, what cannot be asked, and what an environment said by itself", %{
    watch: watch
  } do
    :ok = stop_supervised(CascodeWeb)

    lists = [
      {"Graph",
       fn ->
         {:ok,
          [%{text: "add <a> to-do", url: "http://127.0.0.1:1/"}, %{text: "odd", url: "javascript:alert(1)", at: "no"}]}
       end},
      {"Lab", fn -> raise "a secret" end}
    ]

    start_supervised!({CascodeWeb, environments: ["desk", "watch"], today: lists, password: @password, port: 0})
    assert redirected_to(get(auth(), "/")) == "/environments"
    {:ok, _} = Session.event(watch, %{"type" => "disk", "source" => "monitor", "data" => %{"used" => 0.95}})
    # it is decided beside this, and the page is read once
    assert Enum.any?(1..100, fn _ -> Session.view(watch).asking != [] or Process.sleep(20) != :ok end)

    view = open("/environments")
    render_async(view, 2_000)
    html = render(view)
    assert html =~ "Waiting for your yes" and html =~ "wants to do clean"
    assert html =~ "add &lt;a&gt; to-do" and html =~ ~s(href="http://127.0.0.1:1/")
    refute html =~ "javascript:"
    assert html =~ "Lab could not be asked"
    refute html =~ "a secret"
    assert render(open("/environments/desk/chat")) =~ ">Today<"
  end

  test "Today says so when nothing waits, and takes only lists it can ask" do
    :ok = stop_supervised(CascodeWeb)

    start_supervised!(
      {CascodeWeb,
       environments: ["desk"],
       today: [{"Parts", fn -> {:ok, [%{text: "the graph is down", wrong: true}]} end}],
       password: @password,
       port: 0}
    )

    view = open("/environments")
    render_async(view, 2_000)
    assert view |> element("#for-you") |> render() =~ "Nothing."
    assert view |> element("#went-wrong") |> render() =~ "the graph is down"
    assert_raise ArgumentError, fn -> CascodeWeb.init(environments: ["desk"], today: ["x"], password: @password) end
  end
end
