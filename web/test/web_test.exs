defmodule CascodeWeb.WebTest do
  use ExUnit.Case, async: false
  import Phoenix.ConnTest
  import Phoenix.LiveViewTest
  alias Cascode.Session
  alias CascodeWeb.Test.{Says, Steps}

  @endpoint CascodeWeb.Endpoint
  @password "a-test-password"
  @moduletag :tmp_dir

  setup ctx do
    start_supervised!({Registry, keys: :unique, name: Reg})
    name = {:via, Registry, {Reg, :session}}
    path = Path.join(ctx.tmp_dir, "ledger.jsonl")
    %{name: name, path: path}
  end

  defp start_session(ctx, tier, own \\ []) do
    loop = [ledger_path: ctx.path, tiers: [tier]]
    start_supervised!({Session, [loop: loop, name: ctx.name] ++ own}, id: :session)
  end

  defp start_web(ctx), do: start_supervised!({CascodeWeb, session: ctx.name, password: fn -> @password end, port: 0})

  defp says(does), do: {Says, does: does}

  defp answer(%{"text" => text}), do: {:answer, text, 0.8, %{"model" => "m", "ms" => 1200, "tokens" => 7}}

  defp auth(conn \\ build_conn(), password \\ @password),
    do: Plug.Conn.put_req_header(conn, "authorization", Plug.BasicAuth.encode_basic_auth("me", password))

  defp open(path \\ "/") do
    {:ok, view, _} = live(auth(), path)
    view
  end

  defp say(view, text), do: view |> form("#say", text: text) |> render_submit()

  defp shows(view, text, tries \\ 400) do
    cond do
      render(view) =~ text -> :ok
      tries == 0 -> flunk("never showed #{inspect(text)} in #{render(view)}")
      true -> Process.sleep(10) && shows(view, text, tries - 1)
    end
  end

  defp api(path, body, conn \\ auth()) do
    conn = Plug.Conn.put_req_header(conn, "content-type", "application/json")
    post(conn, path, if(is_binary(body), do: body, else: JSON.encode!(body)))
  end

  defp json(conn), do: JSON.decode!(conn.resp_body)

  test "no page, socket or API call without the password", ctx do
    start_session(ctx, says(&answer/1))
    start_web(ctx)

    for conn <- [build_conn(), auth(build_conn(), "wrong-password")],
        path <- ["/", "/decisions", "/runs/1", "/api/view"] do
      conn = get(conn, path)
      assert conn.status == 401
      refute conn.resp_body =~ "csrf-token"
    end

    assert api("/api/say", %{text: "x"}, build_conn()).status == 401
    assert_raise FunctionClauseError, fn -> live(build_conn(), "/") end
    assert get(build_conn(), "/assets/app.js").status == 401

    # a socket for a page that was not signed in is turned away
    socket = %Phoenix.LiveView.Socket{}
    assert {:halt, _} = CascodeWeb.Standalone.SignedIn.on_mount(:default, %{}, %{}, socket)
    assert {:cont, _} = CascodeWeb.Standalone.SignedIn.on_mount(:default, %{}, %{"signed_in" => true}, socket)

    assert get(build_conn(), "/health").resp_body == "ok"
  end

  test "the password is at least 12 bytes, and is not shown by the supervisor", ctx do
    assert_raise ArgumentError, ~r/12 bytes/, fn -> CascodeWeb.init(session: ctx.name, password: "short") end
    assert_raise ArgumentError, fn -> CascodeWeb.init(session: ctx.name, password: fn -> "short" end) end
    spec = Supervisor.child_spec({CascodeWeb, session: ctx.name, password: fn -> @password end}, [])
    refute inspect(spec) =~ @password
  end

  test "the page runs no script or style but its own, and all it names is served", ctx do
    start_session(ctx, says(&answer/1))
    start_web(ctx)
    conn = get(auth(), "/")
    page = html_response(conn, 200)
    assert page =~ "connecting"
    [csp] = Plug.Conn.get_resp_header(conn, "content-security-policy")
    assert csp =~ "script-src 'self'" and not (csp =~ "unsafe")
    refute page =~ ~r/<script[^>]*>\s*[^\s<]/
    refute page =~ ~r/ style=| on[a-z]+=/

    # as a browser asks for them: Phoenix.ConnTest turns off the check that could refuse a script
    {:ok, {_, port}} = CascodeWeb.Endpoint.server_info(:http)
    {:ok, _} = Application.ensure_all_started(:inets)
    sign_in = {~c"authorization", String.to_charlist(Plug.BasicAuth.encode_basic_auth("me", @password))}

    for [_, path] <- Regex.scan(~r/(?:src|href)="([^"]+)"/, page) do
      url = String.to_charlist("http://127.0.0.1:#{port}#{path}")
      assert {:ok, {{_, 200, _}, _, _}} = :httpc.request(:get, {url, [sign_in]}, [], [])
    end
  end

  test "a message is answered live, its text escaped, and rated", ctx do
    start_session(ctx, says(fn _ -> {:answer, "<b>x</b> **bold** `c`", 0.8, %{"model" => "m", "ms" => 1200}} end))
    start_web(ctx)
    view = open()
    assert render(view) =~ "connected"
    say(view, "hello <i>")
    shows(view, "<strong>bold</strong>")
    html = render(view)
    assert html =~ "&lt;b&gt;x&lt;/b&gt;" and html =~ "<code>c</code>"
    assert html =~ "hello &lt;i&gt;"
    refute html =~ "<b>x" or html =~ "<i>"
    assert html =~ "1.2 s · m"
    refute html =~ "· system2"
    assert html =~ ~s(aria-pressed="false")

    view |> element("button", "Good") |> render_click()
    shows(view, ~s(aria-pressed="true"))
    assert [%{rating: "good"}] = Session.view(ctx.name).turns

    # another window shows the same conversation; a new one empties both
    other = open()
    assert render(other) =~ "hello"
    view |> element("button", "New conversation") |> render_click()
    shows(other, "Ask something")
  end

  test "emphasis in a line, and marks that are not emphasis" do
    in_line = &CascodeWeb.Components.in_line/1

    assert [{:text, "a "}, {:em, "very"}, {:text, " "}, {:em, "good one"}, {:text, ", "}, {:bold, "no"}] =
             in_line.("a *very* _good one_, **no**")

    assert [{:text, "("}, {:em, "snake_case"}, {:text, ")."}] = in_line.("(_snake_case_).")
    assert [{:text, "* a "}, {:em, "list"}, {:text, " line"}] = in_line.("* a *list* line")
    assert [{:code, "*not*"}, {:text, " "}, {:code, "_this_"}] = in_line.("`*not*` `_this_`")

    for text <- [
          "2 * 3 * 4",
          "snake_case_name and __init__",
          "a*b and c*d",
          "* one\n* two",
          "lib/*.ex and test/*",
          "*.ex and *.exs",
          "an *unfinished",
          "an _unfinished",
          "`open and **open"
        ] do
      assert in_line.(text) == [{:text, text}]
    end

    said = &Phoenix.LiveViewTest.render_component(fn a -> CascodeWeb.Components.said(a) end, text: &1)
    assert said.("*<b>*") =~ "<p><em>&lt;b&gt;</em></p>"
    assert said.("```\n*x*\n```") =~ "<code>*x*</code>"
  end

  test "what is active shows as a message lights it, and nothing of it without a picture of now", ctx do
    start_session(ctx, says(&answer/1), now: [graph: CascodeWeb.Test.Graph])
    start_web(ctx)
    view = open()
    assert view |> element("#now") |> render() =~ "nothing yet"
    say(view, "is there tea?")
    shows(view, "Tea &lt;i&gt; <small>Drink</small>")
    assert view |> element("#now meter") |> render() =~ "80%"
    assert [%{"name" => "Tea <i>"}] = json(get(auth(), "/api/view"))["now"]

    stop_supervised!(:session)
    start_session(ctx, says(&answer/1))
    refute has_element?(open(), "#now")
  end

  test "how a message cuts in is chosen on the page; the rules for other sources stay", ctx do
    start_session(ctx, says(&answer/1))
    monitor = %{"filter" => %{"exact" => %{"source" => "monitor"}}, "cut_in" => 0}
    {:ok, _} = Session.configure(ctx.name, %{"interrupt" => [monitor | Session.settings(ctx.name)["interrupt"]]})
    start_web(ctx)
    view = open()
    assert render(view) =~ "A message cuts in"
    view |> element("#interrupting") |> render_change(%{"cut" => "after", "seconds" => "4", "messages" => "each"})
    person = %{"exact" => %{"source" => "person", "type" => "message"}}

    assert %{"messages" => "each", "interrupt" => [%{"filter" => ^person, "cut_in" => 4000}, ^monitor]} =
             Session.settings(ctx.name)

    assert render(view) =~ ~s(value="after" selected)
    view |> element("#interrupting") |> render_change(%{"cut" => "never", "messages" => "last"})
    assert %{"interrupt" => [%{"cut_in" => "never"}, ^monitor]} = Session.settings(ctx.name)
  end

  # a model server that has two models and answers with the name of the one that was asked
  defp gateway do
    {_, port} =
      Cascode.HTTP.serve(fn
        %{method: "GET"}, socket ->
          Cascode.HTTP.respond(
            socket,
            200,
            [],
            ~s({"data":[{"id":"cloud/big"},{"id":"local/small"},{"id":"cloud/decider-1"},) <>
              ~s({"id":"cloud/gift","pricing":{"prompt":"0","completion":"0"},"architecture":{"output_modalities":["text"]}},) <>
              ~s({"id":"cloud/embed","architecture":{"output_modalities":["embeddings"]}}]})
          )

        request, socket ->
          text = "from " <> JSON.decode!(request.body)["model"]
          Cascode.HTTP.start(socket, 200, [{"content-type", "text/event-stream"}])
          delta = %{"choices" => [%{"delta" => %{"content" => text}, "finish_reason" => "stop"}]}
          Cascode.HTTP.chunk(socket, "data: #{JSON.encode!(delta)}\n\ndata: [DONE]\n\n")
      end)

    {Cascode.Tier.System2, gateway: "http://127.0.0.1:#{port}/v1", model: "local/q", local: ["local"], labels: true}
  end

  defp chosen(view), do: view |> element("#model select") |> render()

  test "the model is chosen from those of the gateway, and one outside only for project work", ctx do
    start_session(ctx, gateway())
    start_web(ctx)
    view = open()
    view |> element("#settings summary") |> render_click()
    shows(view, "local/small")
    assert chosen(view) =~ ~r/value="cloud\/big"[^>]*disabled/
    # what costs nothing stands by itself; what only decides, or writes no text, cannot be talked to
    assert chosen(view) =~ ~r/label="Outside, free">\s*<option[^>]*value="cloud\/gift"/
    refute chosen(view) =~ ~r/decider-1|embed/
    view |> element("#model") |> render_change(%{"model" => "local/small"})
    say(view, "hello")
    shows(view, "from local/small")
    render_click(view, "new")
    render_click(view, "mark")
    render_async(view)
    refute chosen(view) =~ ~r/value="cloud\/big"[^>]*disabled/
    view |> element("#model") |> render_change(%{"model" => "cloud/big"})
    say(view, "hello")
    shows(view, "from cloud/big")
    view |> element("#model") |> render_change(%{"model" => ""})
    assert Session.settings(ctx.name)["model"] == nil
  end

  test "off the record there is another conversation, which is gone when one goes back", ctx do
    start_session(ctx, gateway())
    start_web(ctx)
    view = open()
    say(view, "for keeps")
    shows(view, "from local/q")
    # the answer shows before the last line on it is written
    assert Enum.any?(1..500, fn _ -> File.read!(ctx.path) =~ ~s("kind":"outcome") or (Process.sleep(10) && false) end)
    before = File.read!(ctx.path)
    refute render_click(view, "off the record") =~ "for keeps"
    assert has_element?(view, "#off-record")
    say(view, "between us")
    shows(view, "from local/q")
    assert render(view) =~ "between us"
    refute has_element?(view, "button", "Good")
    # another page has the conversation that is kept
    refute render(open()) =~ "between us"
    back = render_click(view, "back")
    assert back =~ "for keeps" and not (back =~ "between us")
    assert File.read!(ctx.path) == before
    refute before =~ "between us"
  end

  test "off the record needs a model", ctx do
    start_session(ctx, says(&answer/1))
    start_web(ctx)
    view = open()
    refute has_element?(view, "button", "Off the record")
    assert ExUnit.CaptureLog.capture_log(fn -> assert render_click(view, "off the record") =~ "no model" end)
  end

  test "a message that has no answer, and a stop", ctx do
    test = self()

    start_session(
      ctx,
      says(fn
        %{"text" => "nothing"} ->
          :abstain

        %{"text" => "wait"} ->
          send(test, {:waiting, self()})
          receive(do: ({:cascode, :interrupt, _} -> {:abstain, %{"reason" => "interrupted"}}))
      end)
    )

    start_web(ctx)
    view = open()
    say(view, "nothing")
    shows(view, "Nothing here knows this yet, and there is no model to ask.")
    refute render(view) =~ "every tier abstained"
    decisions = render(open("/decisions"))
    assert decisions =~ "<th>Level</th>" and not (decisions =~ "Tier")
    say(view, "wait")
    assert_receive {:waiting, _}
    shows(view, "Sending cuts in")
    view |> element("#stop") |> render_click()
    shows(view, "Interrupted.")
  end

  test "an unknown address has a way back, and a tab says whose page it is", ctx do
    start_session(ctx, says(&answer/1))
    start_web(ctx)

    html = html_response(get(auth(), "/nope"), 404)
    assert html =~ "There is no page at this address" and html =~ ~s(<a href="/">)
    assert get(auth(), "/").resp_body =~ ~r/<title[^>]*suffix=" · Cascode"[^>]*>\s*Assistant · Cascode/
  end

  test "a call that waits is shown, and the person's word is sent", ctx do
    start_session(ctx, says(&answer/1))
    start_web(ctx)
    view = open()
    pid = GenServer.whereis(ctx.name)
    call = %{id: 5, run: 1, tool: "note", arguments: "<tea>"}
    send(view.pid, {Session, pid, {:asking, [call]}})
    shows(view, "It wants to use")
    assert render(view) =~ "&lt;tea&gt;"
    view |> element("button", "Refuse") |> render_click()
    send(view.pid, {Session, pid, {:asking, []}})
    shows(view, "Ask something")
    refute render(view) =~ "It wants to use"
    html = render_component(&CascodeWeb.ChatLive.asking/1, call: call)
    refute html =~ "strangers"
    # one that is asked about because of what was read says so
    told = render_component(&CascodeWeb.ChatLive.asking/1, call: Map.put(call, :untrusted, ["web_fetch", "<b>"]))
    assert told =~ "strangers can write (web_fetch, &lt;b&gt;)"
    assert html =~ "Allow" and html =~ "Refuse" and html =~ ~s(phx-value-asked="5")
  end

  test "a run as a tree with a sub-agent, the share of the time, and whole entries", ctx do
    start_session(ctx, {Steps, []})
    start_web(ctx)
    {:ok, id} = Session.say(ctx.name, "go")
    turn = Session.await(ctx.name, id, 5_000)
    assert turn.run

    chat = open()
    assert render(chat) =~ ~s(href="/runs/#{turn.run}")

    view = open("/runs/#{turn.run}")
    assert has_element?(view, "h2", "go")
    assert has_element?(view, "ol.tree > li", "read")
    assert has_element?(view, "ol.tree > li ol.tree li", "search")
    refute has_element?(view, "ol.tree > li > ol.tree > li ol.tree li", "read")
    assert has_element?(view, "progress[max='20']")
    assert render(view) =~ "&lt;b&gt;a&lt;/b&gt;"

    read = Enum.find(turn.steps, &(&1.name == "read"))
    view |> element("button[phx-value-seq='#{read.id}']") |> render_click()
    shows(view, "&quot;tool&quot;: &quot;read&quot;")
    view |> element("button[phx-value-seq='#{read.id}']") |> render_click()
    refute render(view) =~ "&quot;tool&quot;"

    for run <- ["999999", "abc", "1x", "-", "99999999999999999999999"] do
      html = render(open("/runs/#{run}"))
      assert html =~ "There is no run" and html =~ "Back to the chat"
    end
  end

  test "decisions, newest first", ctx do
    start_session(
      ctx,
      says(fn
        %{"text" => "none"} -> :abstain
        input -> answer(input)
      end)
    )

    start_web(ctx)
    view = open("/decisions")
    assert render(view) =~ "Nothing has been said"
    {:ok, a} = Session.say(ctx.name, "first")
    Session.await(ctx.name, a, 5_000)
    {:ok, b} = Session.say(ctx.name, "none")
    Session.await(ctx.name, b, 5_000)
    shows(view, "none given")
    html = render(view)
    assert html =~ "80%" and html =~ "1.2 s"
    {first, _} = :binary.match(html, "decision-#{b}")
    {second, _} = :binary.match(html, "decision-#{a}")
    assert first < second
    view |> element("#decision-#{a} button", "Bad") |> render_click()
    shows(view, ~s(aria-pressed="true"))
    assert %{rating: "bad"} = Enum.find(Session.view(ctx.name).turns, &(&1.id == a))
    assert has_element?(view, "[aria-current=page]", "Decisions")
  end

  test "the page waits for a session that is not there yet, and finds it again after a restart", ctx do
    start_web(ctx)
    view = open()
    assert render(view) =~ "not answering"
    assert get(build_conn(), "/health").status == 503
    assert api("/api/say", %{text: "x"}).status == 503
    assert get(auth(), "/api/view").status == 503

    start_session(ctx, says(&answer/1))
    shows(view, "connected")
    assert get(build_conn(), "/health").status == 200
    say(view, "one")
    shows(view, "one")

    pid = GenServer.whereis(ctx.name)
    ExUnit.CaptureLog.capture_log(fn -> Process.exit(pid, :kill) end)
    shows(view, "not answering")
    shows(view, "connected")
    refute GenServer.whereis(ctx.name) == pid
    say(view, "two")
    shows(view, "two")
  end

  test "a conversation is marked as project work by a button, before it has a message", ctx do
    path = ctx.path
    opts = [gateway: "http://127.0.0.1:9/v1", model: "local/q", local: ["local"], labels: true]
    start_supervised!({Session, loop: [ledger_path: path, tiers: [{Cascode.Tier.System2, opts}]], name: ctx.name})
    start_web(ctx)
    view = open()
    shows(view, "Project work")
    view |> element("button", "Project work") |> render_click()
    assert Session.label(ctx.name) == :open
    shows(view, "may go outside")
    :ok = Session.new(ctx.name)
    shows(view, "phx-click=\"mark\"")
    refute render(view) =~ "may go outside"
  end

  test "without labels there is no such button", ctx do
    start_session(ctx, says(&answer/1))
    start_web(ctx)
    refute render(open()) =~ "Project work"
  end

  test "the API", ctx do
    test = self()

    start_session(
      ctx,
      says(fn
        %{"text" => "hold"} -> send(test, {:holding, self()}) && receive(do: (:go -> answer(%{"text" => "held"})))
        %{"type" => type} -> answer(%{"text" => "saw " <> type})
        input -> answer(input)
      end)
    )

    start_web(ctx)
    assert %{"id" => id} = json(api("/api/say", %{text: "a"}))
    assert %{"state" => "answered", "reply" => "b", "tier" => _} = json(api("/api/say", %{text: "b", wait: true}))
    refute api("/api/say", %{text: "c", wait: true}).resp_body =~ "mark"
    assert %{"turns" => turns, "asking" => []} = json(get(auth(), "/api/view"))
    assert id in Enum.map(turns, & &1["id"])
    assert api("/api/rate", %{id: id, good: true, note: "n"}).status == 200
    assert Enum.find(Session.view(ctx.name).turns, &(&1.id == id)).rating == "good"
    assert api("/api/interrupt", %{}).status == 200
    assert api("/api/interrupt", "").status == 200

    event = %{type: "alert", source: "monitor"}

    assert %{"state" => "answered", "reply" => "saw alert", "source" => "monitor", "type" => "alert"} =
             json(api("/api/event", %{event: event, wait: true}))

    assert %{"id" => _} = json(api("/api/event", %{event: event, replace: true}))

    assert %{"state" => "answered", "decision" => seq} =
             json(api("/api/event", %{event: Map.put(event, :id, "e-1"), wait: true}))

    assert %{"decision" => ^seq} =
             json(api("/api/outcome", %{event: "e-1", source: "monitor", outcome: %{source: "env", result: "good"}}))

    # the session's own is in the ledger beside it, and only the session writes one; neither is a person's word
    said = for %{"entry" => %{"kind" => "outcome", "decision" => ^seq} = e} <- Cascode.Ledger.read(ctx.path), do: e
    assert [%{"source" => "session", "ended" => "answered"}, %{"source" => "env"}] = Enum.map(said, & &1["outcome"])
    assert api("/api/outcome", %{decision: seq, outcome: %{source: "session"}}).status == 400
    assert %{rating: nil, id: rated} = Enum.find(Session.view(ctx.name).turns, &(&1.decision == seq))
    assert api("/api/rate", %{id: rated, good: false}).status == 200
    assert api("/api/outcome", %{decision: seq, outcome: %{source: "env", result: "good"}}).status == 200
    assert %{"turns" => turns} = json(get(auth(), "/api/view"))
    assert Enum.find(turns, &(&1["id"] == rated))["rating"] == "bad"

    assert api("/api/outcome", %{decision: seq + 99, outcome: %{source: "env"}}).status == 404
    assert api("/api/outcome", %{decision: seq, outcome: %{result: "good"}}).status == 400
    assert api("/api/outcome", %{decision: seq}).status == 400

    assert %{"messages" => "last"} = json(get(auth(), "/api/settings"))
    assert %{"messages" => "each"} = json(api("/api/settings", %{messages: "each"}))
    assert api("/api/settings", %{messages: "some"}).status == 400

    for {path, body, status} <- [
          {"/api/say", %{}, 400},
          {"/api/say", %{text: "  "}, 400},
          {"/api/say", %{text: 1}, 400},
          {"/api/say", %{text: "x", wait: "yes"}, 400},
          {"/api/say", "{not json", 400},
          {"/api/say", "[1]", 400},
          {"/api/event", %{}, 400},
          {"/api/event", %{event: "tick"}, 400},
          {"/api/event", %{event: %{type: "t"}}, 400},
          {"/api/event", %{event: %{type: "t", source: "s"}, replace: 1}, 400},
          {"/api/rate", %{id: "1", good: true}, 400},
          {"/api/rate", %{id: 1}, 400},
          {"/api/rate", %{id: 1, good: true, note: 3}, 400},
          {"/api/rate", %{id: 12345, good: true}, 404},
          {"/api/answer", %{id: 12345, yes: true}, 404},
          {"/api/nothing", %{}, 404}
        ] do
      conn = api(path, body)
      assert {conn.status, path, body} == {status, path, body}
      assert %{"message" => message} = json(conn)
      assert is_binary(message)
    end

    wrong = auth() |> Plug.Conn.put_req_header("content-type", "text/plain") |> post("/api/say", ~s({"text":"x"}))
    assert wrong.status == 415

    form =
      auth() |> Plug.Conn.put_req_header("content-type", "application/x-www-form-urlencoded") |> post("/api/new", "")

    assert form.status == 415

    # a client that hangs up during a wait does no harm
    waiter = Task.async(fn -> api("/api/say", %{text: "hold", wait: true}) end)
    assert_receive {:holding, holder}, 5_000
    Task.shutdown(waiter, :brutal_kill)
    send(holder, :go)
    assert %{"state" => "answered", "reply" => "after"} = json(api("/api/say", %{text: "after", wait: true}))
    assert api("/api/new", %{}).status == 200
    assert %{"turns" => []} = json(get(auth(), "/api/view"))
  end
end
