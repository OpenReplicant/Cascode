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

  test "settings change on the page, and what the loop may do is only shown", ctx do
    view = open("/environments/watch")
    assert has_element?(view, "#unchanged")
    set = %{"source" => "monitor", "count" => "5", "seconds" => "1.5", "age" => "20"}

    assert has_element?(view, "#senses form.row input[name=on][checked]")
    # unticked, a box is not sent
    render_submit(view, "sense", set)

    assert %{"on" => false, "limit" => %{"count" => 5, "ms" => 1500}, "age_ms" => 20_000} =
             Session.settings(ctx.watch)["senses"]["monitor"]

    shows(view, "Saved")
    render_submit(view, "sense", %{set | "count" => "many"})
    assert has_element?(view, "#senses .bad", "are numbers")
    render_submit(view, "sense", %{set | "count" => "0"})
    assert has_element?(view, "#senses .bad", "senses.monitor.limit")

    rules = &(view |> element("#rules form") |> render_submit(%{"value" => &1}))
    rules.("{")
    assert has_element?(view, "#rules .bad", "not JSON")
    rules.(~s([{"when": {"field": "data.used", "gt": 0}, "action": "erase"}]))
    assert has_element?(view, "#rules .bad", "there is no action")
    rules.(~s([{"when": {"field": "data.used", "gt": 0}, "action": "leave it"}]))
    assert has_element?(view, "#levels li li", "data.used is above 0")
    assert has_element?(view, "#changed", "rules")

    view |> element("#changed button[phx-value-name=rules]") |> render_click()
    assert Session.settings(ctx.watch)["rules"] == hd(tl(@watch["levels"]))["rules"]
    view |> element("#changed button[phx-value-name=senses]") |> render_click()
    assert has_element?(view, "#unchanged")

    # the actions are a table, with nothing in it to press or fill in
    assert has_element?(view, "#actions td", "the tool tell")
    refute has_element?(view, "#actions :is(input, button, select, textarea, form)")
    assert {:error, _} = Session.configure(ctx.watch, %{"actions" => %{}})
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
end
