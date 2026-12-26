defmodule Cascode.EnvironmentAgentTest do
  # the agent of an environment, as its file describes it: against a scripted model, a scripted graph and a scripted MCP server
  use ExUnit.Case, async: true
  alias Cascode.{Environment, HTTP, Ledger, Session, StubGateway}
  alias Cascode.System2.Loop

  @moduletag :tmp_dir

  defp desk(model, more \\ %{}) do
    Map.merge(
      %{
        "name" => "a#{System.unique_integer([:positive])}",
        "senses" => %{"person" => %{"from" => "person"}},
        "levels" => [Map.merge(%{"level" => "model", "model" => "local/m", "local" => ["local"]}, model)]
      },
      more
    )
  end

  defp begin(ctx, map, own \\ []) do
    path = Path.join(ctx.tmp_dir, "ledger.jsonl")
    start_supervised!({Environment, Keyword.merge([from: map, ledger: path], own)}, id: :env)
    {Environment.session(map["name"]), path}
  end

  defp again(ctx, map, own \\ []) do
    :ok = stop_supervised(:env)
    begin(ctx, map, own)
  end

  defp ask(session, text) do
    {:ok, id} = Session.say(session, text)
    Session.await(session, id)
  end

  defp wrong(model, own \\ []) do
    {:error, why} = Environment.load([from: desk(Map.merge(%{"gateway" => "http://127.0.0.1:1/v1"}, model))] ++ own)
    why
  end

  defp secret(value) do
    name = "AGENT_TEST_#{System.unique_integer([:positive])}"
    System.put_env(name, value)
    on_exit(fn -> System.delete_env(name) end)
    name
  end

  # tells the test what it was asked and answers by path
  defp server(answers) do
    test = self()

    {_, port} =
      HTTP.serve(fn r, socket ->
        body = JSON.decode!(r.body)
        send(test, {:asked, r.path, r.headers["authorization"], body})
        HTTP.respond(socket, 200, [{"content-type", "application/json"}], JSON.encode!(answers.(r.path, body)))
      end)

    "http://127.0.0.1:#{port}"
  end

  defp graph do
    server(fn
      "/api/recall", _ -> %{"passages" => [%{"text" => "The desktop uses port 8100.", "title" => "ports"}]}
      "/api/add", _ -> %{}
    end)
  end

  defp names(request), do: for(t <- request["tools"] || [], do: t["function"]["name"])
  defp system(request), do: hd(request["messages"])["content"]

  test "has a prompt of its own, files, memory and the settings of its model", ctx do
    File.write!(Path.join(ctx.tmp_dir, "prompt.md"), "You are the desk.\n")
    File.mkdir_p!(Path.join(ctx.tmp_dir, "work"))
    File.write!(Path.join(ctx.tmp_dir, "work/a.txt"), "the door is blue")
    File.write!(Path.join(ctx.tmp_dir, "work/keys.txt"), "nobody sees this")

    {gateway, requests} =
      StubGateway.start([{"read", %{"path" => "a.txt"}}, {"read", %{"path" => "keys.txt"}}, "Blue."], Loop)

    {url, key} = {graph(), secret("graph-key")}

    map =
      desk(%{
        "gateway" => gateway,
        "prompt_file" => "prompt.md",
        "thinking" => "low",
        "think_tokens" => %{"first" => 60, "tools" => 0},
        "think_models" => ["local"],
        "tools" => ["read", "recall", "note"],
        "files" => %{"path" => "work", "denied" => ["keys.txt"]},
        "memory" => %{
          "from" => "graph",
          "url" => url,
          "key" => key,
          "board" => "talk",
          "boards" => ["talk", "docs"],
          "name" => "desk",
          "recall" => 7,
          "remind" => 2,
          "note" => true,
          "keep" => %{"idle_ms" => 50, "person" => "Someone"}
        }
      })

    file = Path.join(ctx.tmp_dir, "desk.json")
    File.write!(file, JSON.encode!(map))
    path = Path.join(ctx.tmp_dir, "ledger.jsonl")
    start_supervised!({Environment, from: file, ledger: path}, id: :env)
    session = Environment.session(map["name"])

    assert %{reply: "Blue."} = ask(session, "Which colour is the door?")
    [first, second, third] = requests.()
    assert system(first) =~ "You are the desk."
    assert first["reasoning_effort"] == "low"
    assert for(r <- [first, second, third], do: r["thinking_budget_tokens"]) == [60, 0, 0]
    assert Enum.sort(names(first)) == ["note", "read", "recall"]
    assert JSON.encode!(second["messages"]) =~ "the door is blue"
    refute JSON.encode!(third["messages"]) =~ "nobody sees this"

    # what came with the message, from both boards, with the key that only its name stands for
    assert_receive {:asked, "/api/recall", "Bearer graph-key", %{"boards" => ["talk", "docs"], "limit" => 2}}
    assert JSON.encode!(first["messages"]) =~ "port 8100"
    # and what was said is kept once it is quiet
    assert_receive {:asked, "/api/add", _, %{"board" => "talk", "nodes" => [%{"key" => "desk/" <> _}]} = kept}, 2_000
    assert JSON.encode!(kept) =~ "Someone"
    refute File.read!(path) =~ "graph-key"
    refute inspect(Session.environment(session)) =~ "graph-key"

    # other words in the prompt's file are another version
    {:ok, one} = Environment.load(from: file)
    File.write!(Path.join(ctx.tmp_dir, "prompt.md"), "You are the door.")
    {:ok, two} = Environment.load(from: file)
    assert one.version != two.version
  end

  test "has helpers, each with its own tools, prompt and caps, and one that goes on in the same conversation", ctx do
    File.write!(Path.join(ctx.tmp_dir, "a.txt"), "the door is blue")

    {gateway, requests} =
      StubGateway.start(
        [
          {"delegate", %{"agent" => "reader", "brief" => "the colour of the door"}},
          {"read", %{"path" => "a.txt"}},
          "It is blue.",
          "Blue, says the reader."
        ],
        Loop
      )

    map =
      desk(%{
        "gateway" => gateway,
        "tools" => ["delegate"],
        "files" => %{"path" => ctx.tmp_dir},
        "agents" => %{
          "reader" => %{
            "about" => "reads files",
            "prompt" => "You read.",
            "model" => "local/small",
            "tools" => ["read"],
            "files" => %{"path" => ctx.tmp_dir},
            "steps" => 4
          },
          "looker" => %{
            "about" => "looks further",
            "in_place" => true,
            "tools" => ["read"],
            "files" => %{"path" => ctx.tmp_dir}
          }
        }
      })

    {session, path} = begin(ctx, map)
    assert %{reply: "Blue, says the reader."} = ask(session, "Which colour is the door?")
    [first, second | _] = requests.()

    assert JSON.encode!(first["tools"]) =~ "reader: reads files" and
             JSON.encode!(first["tools"]) =~ "looker: looks further"

    assert second["model"] == "local/small" and system(second) =~ "You read." and names(second) == ["read"]
    runs = for %{"entry" => %{"kind" => "run"} = e} <- Ledger.read(path), do: e
    assert [_, %{"agent" => "reader", "caps" => %{"steps" => 4}}] = runs
  end

  test "has the tools of an MCP server, with its key, and those that the program gives", ctx do
    url =
      server(fn "/mcp", %{"id" => id} ->
        %{
          "jsonrpc" => "2.0",
          "id" => id,
          "result" => %{"resultType" => "complete", "content" => [%{"type" => "text", "text" => "sunny"}]}
        }
      end)

    {gateway, requests} =
      StubGateway.start([{"weather", %{"place" => "here", "units" => "f"}}, {"dice", %{}}, "Sunny, and a six."], Loop)

    input = %{"type" => "object", "properties" => %{"place" => %{"type" => "string"}, "units" => %{"type" => "string"}}}
    key = secret("mcp-key")

    map =
      desk(%{
        "gateway" => gateway,
        "tools" => ["weather", "dice"],
        "ask" => ["dice"],
        "servers" => %{
          "sky" => %{
            "url" => url <> "/mcp",
            "key" => key,
            "tools" => %{
              "weather" => %{
                "as" => "get_weather",
                "about" => "the weather of a place",
                "input" => input,
                "always" => %{"units" => "c"},
                "for" => ["private"]
              }
            }
          }
        }
      })

    dice = %{
      name: "dice",
      description: "throws a die",
      parameters: %{"type" => "object"},
      example: %{},
      for: [:private],
      run: fn _ -> {:ok, "6"} end
    }

    {session, path} = begin(ctx, map, tools: [dice])
    Session.subscribe(session)
    {:ok, id} = Session.say(session, "Weather?")
    # the call that waits for a yes
    assert_receive {Session, _, {:asking, [%{id: call, tool: "dice"}]}}, 2_000
    :ok = Session.answer(session, call, true)
    assert %{reply: "Sunny, and a six."} = Session.await(session, id)

    assert_receive {:asked, "/mcp", "Bearer mcp-key", %{"params" => %{"name" => "get_weather", "arguments" => args}}}
    assert args == %{"place" => "here", "units" => "c"}
    assert JSON.encode!(List.last(requests.())["messages"]) =~ "sunny"
    refute File.read!(path) =~ "mcp-key"
  end

  test "is checked, and each place that is wrong is named", ctx do
    here = ctx.tmp_dir
    File.write!(Path.join(here, "bad.json"), "no")
    tool = %{"about" => "x", "input" => %{"type" => "object"}, "for" => ["open"]}

    for {model, why} <- [
          {%{"prompt_file" => "gone.md"}, "levels.0.prompt_file: gone.md: no such file"},
          {%{"prompt" => "a", "prompt_file" => "b"}, "either this or prompt_file"},
          {%{"recipes" => Path.join(here, "bad.json")}, "this is not a JSON object"},
          {%{"recipes" => %{"local" => ["local"]}}, "a recipe table needs"},
          {%{"steps" => 0}, "levels.0.steps: a whole number above 0"},
          {%{"files" => %{"path" => "/nowhere-at-all"}}, "levels.0.files.path: the path of a folder that is there"},
          {%{"files" => %{"path" => here, "denied" => "x"}}, "levels.0.files.denied: a list"},
          {%{"memory" => %{"url" => "http://x"}}, "levels.0.memory.from: graph"},
          {%{"memory" => %{"from" => "graph", "url" => "http://x"}}, "levels.0.memory.board"},
          {%{"memory" => %{"from" => "graph", "url" => "http://x", "board" => "b", "key" => "sk-abc"}},
           "levels.0.memory.key: the name of an environment variable"},
          {%{"tools" => ["fly"]}, "levels.0.tools: there is no tool fly"},
          {%{"tools" => ["read"]}, "the run needs tools with nothing behind them: read"},
          {%{"tools" => ["tell"]}, "tell was given at the start without a description"},
          {%{"think_tokens" => %{"then" => 1}}, "levels.0.think_tokens: a whole number, 0 for none"},
          {%{"think_tokens" => 5}, ":think_tokens needs :think_models"},
          {%{"think_models" => "m"}, "levels.0.think_models: a list"},
          {%{"ask" => ["fly"]}, "levels.0.ask: there is no tool fly"},
          {%{"agents" => %{"Big One" => %{"about" => "x"}}}, "levels.0.agents.Big One.: a name is"},
          {%{"agents" => %{"a" => %{}}}, "levels.0.agents.a.about: what it is for"},
          {%{"agents" => %{"a" => %{"about" => "x", "gateway" => "http://x"}}},
           "levels.0.agents.a.gateway: there is no such key"},
          {%{"agents" => %{"a" => %{"about" => "x", "in_place" => true, "model" => "m"}}}, "it takes no model"},
          {%{"agents" => %{"a" => %{"about" => "x", "memory" => %{"recall" => 3}}}}, "the agent has none"},
          {%{"agents" => %{"a" => %{"about" => "x", "remote" => %{"socket" => "/x", "cwd" => "/w"}}}},
           "levels.0.agents.a.remote.for"},
          {%{"servers" => %{"s" => %{"url" => "x", "tools" => %{"t" => tool}}}}, "levels.0.servers.s.url"},
          {%{"servers" => %{"s" => %{"url" => "http://x", "tools" => %{"t" => tool}}}}, "nothing has the tool t"},
          {%{"servers" => %{"s" => %{"url" => "http://x", "tools" => %{"read" => tool}}}}, "a tool of Cascode's own"},
          # a tool that sends what it is given outside may not stand beside what is private
          {%{
             "files" => %{"path" => here},
             "tools" => ["read", "t"],
             "servers" => %{
               "s" => %{
                 "url" => "http://x",
                 "tools" => %{"t" => Map.merge(tool, %{"for" => ["private"], "sends" => true})}
               }
             }
           }, "it may not have read"}
        ] do
      got = wrong(model, tools: [%{name: "tell", run: fn _ -> {:ok, ""} end}])
      assert got =~ why, "#{inspect(model)} gave #{got}"
      refute got =~ "sk-abc"
    end

    assert wrong(%{"gateway" => nil}) =~ "levels.0.gateway: it needs a gateway and a model"
  end

  test "how it goes about its work changes while it runs, holds after a restart, and goes back", ctx do
    {gateway, requests} = StubGateway.start(["ok"], Loop)

    map =
      desk(%{
        "gateway" => gateway,
        "prompt" => "You are one.",
        "steps" => 9,
        "agents" => %{
          "a" => %{"about" => "helps", "prompt" => "You help."},
          "b" => %{"about" => "looks", "in_place" => true}
        }
      })

    {session, path} = begin(ctx, map)
    said = fn session -> ask(session, "x") && List.last(requests.()) end

    assert %{"agent" => %{"prompt" => "You are one.", "steps" => 9, "agents" => %{"a" => %{"on" => true}}}} =
             Session.settings(session)

    assert system(said.(session)) =~ "You are one."

    {:ok, _} =
      Session.configure(session, %{"agent" => %{"prompt" => "You are two.", "thinking" => "high", "steps" => 3}})

    {:ok, _} = Session.configure(session, %{"agent" => %{"agents" => %{"a" => %{"on" => false}}}})

    check = fn session ->
      request = said.(session)
      assert system(request) =~ "You are two." and request["reasoning_effort"] == "high"
      assert JSON.encode!(request["tools"]) =~ "b: looks"
      refute JSON.encode!(request["tools"]) =~ "a: helps"

      assert %{"caps" => %{"steps" => 3}} =
               for(%{"entry" => %{"kind" => "run"} = e} <- Ledger.read(path), do: e) |> List.last()
    end

    check.(session)

    for {bad, why} <- [
          {%{"tools" => ["read"]}, "agent.tools: this is changed in the description"},
          {%{"gateway" => "http://x"}, "agent.gateway: this is changed in the description"},
          {%{"steps" => "3"}, "agent.steps: a whole number"},
          {%{"prompt" => " "}, "agent.prompt: a text"},
          {%{"agents" => %{"c" => %{"on" => true}}}, "agent.agents.c: there is no such helper"},
          {%{"agents" => %{"a" => %{"files" => %{}}}}, "agent.agents.a.files: this is changed in the description"},
          {%{"agents" => %{"b" => %{"thinking" => "low"}}}, "it thinks as the agent does"},
          {%{"agents" => %{"b" => %{"think_tokens" => 5}}}, "names no think_models"},
          {%{"think_tokens" => -1}, "agent.think_tokens: a whole number"}
        ] do
      assert {:error, got} = Session.configure(session, %{"agent" => bad})
      assert got =~ why
    end

    {session, _} = again(ctx, map)
    check.(session)
    {:ok, _} = Session.reset(session, ["agent"])
    request = said.(session)
    assert system(request) =~ "You are one." and request["reasoning_effort"] == nil
    assert JSON.encode!(request["tools"]) =~ "a: helps"
  end

  test "what is set goes over the recipe of its class", ctx do
    {gateway, requests} = StubGateway.start(["ok"], Loop)

    recipes = %{
      "local" => ["local"],
      "classes" => %{
        "talk" => %{
          "steps" => 5,
          "request" => %{"reasoning_effort" => "low"},
          "think_tokens" => 60,
          "models" => %{"local only" => "local/r"}
        }
      }
    }

    File.write!(Path.join(ctx.tmp_dir, "recipes.json"), JSON.encode!(recipes))

    model = %{
      "gateway" => gateway,
      "recipes" => Path.join(ctx.tmp_dir, "recipes.json"),
      "class" => "talk",
      "think_models" => ["local"]
    }

    {session, path} = begin(ctx, update_in(desk(model)["levels"], fn [l] -> [Map.delete(l, "model")] end))
    ask(session, "x")
    assert %{"model" => "local/r", "reasoning_effort" => "low", "thinking_budget_tokens" => 60} = List.last(requests.())
    {:ok, _} = Session.configure(session, %{"agent" => %{"steps" => 2, "thinking" => "high", "think_tokens" => 0}})
    ask(session, "y")
    assert %{"model" => "local/r", "reasoning_effort" => "high", "thinking_budget_tokens" => 0} = List.last(requests.())
    {:ok, _} = Session.configure(session, %{"agent" => %{"think_tokens" => nil}})
    ask(session, "z")
    refute is_map_key(List.last(requests.()), "thinking_budget_tokens")
    assert [5, 2, 2] = for(%{"entry" => %{"kind" => "run", "caps" => c}} <- Ledger.read(path), do: c["steps"])
  end

  test "an environment without a model has no agent to set", ctx do
    rule = %{"when" => %{"field" => "text", "exists" => true}, "action" => "hello"}
    {session, _} = begin(ctx, desk(%{}, %{"levels" => [%{"level" => "rules", "rules" => [rule]}]}))
    refute Map.has_key?(Session.settings(session), "agent")
    assert {:error, why} = Session.configure(session, %{"agent" => %{"steps" => 1}})
    assert why =~ "no model"
  end
end
