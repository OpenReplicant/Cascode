defmodule Cascode.BetweenTest do
  use ExUnit.Case, async: true
  alias Cascode.{Between, HTTP, JSON, Quiet, Slot, Talk}
  alias Cascode.Between.Question

  @how %{"system" => ["<s>", "</s>"], "user" => ["<u>", "</u>"], "reply" => ["<r>", "</r>"]}

  # a model server that answers a prompt by what it ends with: `[{end, answer}]`, or a function of the prompt, or `:hang`
  defp model(answers) do
    test = self()

    {_, port} =
      HTTP.serve(fn request, socket ->
        body = JSON.decode!(request.body)
        send(test, {:asked, body["id_slot"], body["prompt"], body})

        cond do
          body["n_predict"] == 0 ->
            HTTP.respond(socket, 200, [], "{}")

          true ->
            {_, said} = Enum.find(answers, {"", ""}, fn {ends, _} -> String.ends_with?(body["prompt"], ends) end)
            said = if is_function(said), do: said.(body["prompt"]), else: said
            HTTP.start(socket, 200, [])
            if said == :hang, do: Process.sleep(:infinity)
            HTTP.chunk(socket, "data: " <> JSON.encode!(%{"content" => said}) <> "\n\n")
            HTTP.chunk(socket, ~s(data: {"content":"","stop":true,"tokens_evaluated":90,"tokens_predicted":10}\n\n))
        end
      end)

    for id <- [0, 1], do: %Slot{url: "http://127.0.0.1:#{port}", how: @how, id: id}
  end

  defp start(slots, questions, opts \\ []) do
    talk = Talk.new(@how, "You are a friend.")
    between = start_supervised!({Between, [slots: slots, talk: talk, questions: questions] ++ opts})
    :ok = Between.subscribe(between)
    between
  end

  defp q(name, more),
    do: Map.merge(%{"name" => name, "after_seconds" => 0, "ask" => [%{"as" => "a", "ask" => "What?"}]}, more)

  test "a promise raises its question, which is answered after the talk, and what it wants is an event" do
    slots =
      model([
        {"What did I say I would do?\nI said", " that I would look up the price of oats."},
        {~S({"do": "), ~S(look up: the price of oats"})}
      ])

    promised =
      q("promised", %{
        "when" => %{"field" => "reply", "matches" => "(?i)let me look"},
        "ask" => [%{"as" => "said", "ask" => "What did I say I would do?", "start" => "I said"}],
        "then" => %{"choose" => ["look up", "tell them"]}
      })

    b = start(slots, [promised])
    {slot, prompt} = Between.begin(b, "What do oats cost?")
    assert slot.id == 0
    assert prompt == "<s>You are a friend.</s><u>What do oats cost?</u><r>"

    :ok = Between.turn(b, "Morning", "Morning!", 20)
    refute_receive {:asked, _, _, _}, 50
    :ok = Between.turn(b, "What do oats cost?", "Let me look up the price of oats.", 40)

    assert_receive {Between, ^b, %{"type" => "between.answer", "source" => "between", "data" => answer}}, 2000

    assert answer == %{
             "question" => "promised",
             "as" => "said",
             "ask" => "What did I say I would do?",
             "answer" => "I said that I would look up the price of oats."
           }

    assert_receive {Between, ^b, %{"type" => "between.do", "data" => what}}, 2000

    assert what == %{
             "question" => "promised",
             "do" => "look up",
             "about" => "the price of oats",
             "asked" => "What do oats cost?"
           }

    # the thought goes on from the talk word for word, and is cut off again after it
    talk =
      "<s>You are a friend.</s><u>Morning</u><r>Morning!</r><u>What do oats cost?</u><r>Let me look up the price of oats.</r><u>"

    assert_receive {:asked, 0, ^talk <> "(It is quiet" <> _, %{"n_predict" => 120, "stop" => ["\n"]}}
    assert_receive {:asked, 0, ^talk, %{"n_predict" => 0}}, 2000

    # the same again is nothing new
    :ok = Between.turn(b, "And now?", "Let me look up the price of oats.", 50)
    assert_receive {Between, ^b, %{"type" => "between.answer"}}, 2000
    refute_receive {Between, ^b, %{"type" => "between.do"}}, 100
  end

  test "whoever speaks comes first: the thought ends, and is asked again in the next silence" do
    b = start(model([{"What?\n", :hang}]), [q("told", %{})])
    :ok = Between.turn(b, "I have a dog", "Nice!", 20)
    assert_receive {:asked, 0, _, _}, 2000

    {us, :ok} = :timer.tc(fn -> Between.heard(b) end)
    assert us < 200_000
    assert {_, ["told"]} = Between.look(b)
    refute_receive {:asked, _, _, _}, 100

    :ok = Between.nothing(b)
    assert_receive {:asked, 0, _, _}, 2000
  end

  test "a note: what is new, sorted by a small question in the other slot; not one that is made up, nor the same twice" do
    told =
      q("told", %{
        "ask" => [
          %{"as" => "learned", "ask" => "They said: \"{asked}\" What is new?", "start" => "New is that"},
          %{"as" => "kind", "ask" => "Line: {learned}", "one_of" => ["fact", "moment"], "blank" => ["Sort it."]}
        ],
        "then" => %{"note" => "learned", "when" => %{"kind" => ["fact"]}}
      })

    slots =
      model([
        {"\"My sister Ade lives in Leeds\" What is new?\nNew is that", " their sister Ade lives in Leeds."},
        {"\"Ade is in Leeds, as I said\" What is new?\nNew is that", " their sister Ade lives in Leeds."},
        {"\"I saw my brother\" What is new?\nNew is that", " their brother Tom has 3 boats."},
        {"\"I laughed\" What is new?\nNew is that", " they laughed."},
        {"<u>Line: they laughed.</u><r>", "moment"},
        {"</u><r>", "fact"}
      ])

    b = start(slots, [told])
    :ok = Between.turn(b, "My sister Ade lives in Leeds", "Oh!", 20)

    assert_receive {Between, ^b,
                    %{"type" => "between.note", "data" => %{"note" => "Their sister Ade lives in Leeds."}}},
                   2000

    assert_receive {:asked, 1, "<s>Sort it.</s><u>Line: their sister Ade lives in Leeds.</u><r>",
                    %{"grammar" => ~S(root ::= "fact" | "moment")}}

    for said <- ["Ade is in Leeds, as I said", "I saw my brother", "I laughed"] do
      :ok = Between.turn(b, said, "Oh!", 30)
      assert_receive {Between, ^b, %{"data" => %{"as" => "learned"}}}, 2000
      assert_receive {Between, ^b, %{"data" => %{"as" => "kind"}}}, 2000
    end

    refute_receive {Between, ^b, %{"type" => "between.note"}}, 100
  end

  test "a thought that was ended goes on with the answers that it had" do
    two =
      q("two", %{
        "ask" => [%{"as" => "a", "ask" => "First?", "start" => "I"}, %{"as" => "b", "ask" => "Then, after {a}?"}]
      })

    b = start(model([{"First?\nI", " sing."}, {"I sing.\n\nThen, after sing.?\n", :hang}]), [two])
    :ok = Between.turn(b, "q1", "r1", 20)
    assert_receive {Between, ^b, %{"data" => %{"as" => "a", "answer" => "I sing."}}}, 2000
    assert_receive {:asked, 0, "<s>You are a friend.</s><u>q1</u><r>r1</r><u>(" <> _, %{"stop" => _}}
    assert_receive {:asked, 0, _, _}, 2000

    {_, _} = Between.begin(b, "q2")
    :ok = Between.turn(b, "q2", "r2", 40)
    assert_receive {:asked, 0, prompt, _}, 2000
    # over the talk as it was, without what came after it
    assert "<s>You are a friend.</s><u>q1</u><r>r1</r><u>(It is quiet" <> _ = prompt
    assert String.ends_with?(prompt, "First?\nI sing.\n\nThen, after sing.?\n")
    refute_received {Between, ^b, _}
  end

  test "a long talk is made shorter in the other slot, with what is still open, and goes on there" do
    leaving =
      q("leaving", %{
        "on" => "leaving",
        "ask" => [%{"as" => "open", "ask" => "What is open?", "start" => "Open is"}, %{"as" => "none", "ask" => "And?"}],
        "then" => %{"carry" => ["open", "none"]}
      })

    # later on nothing is open any more
    open = fn prompt -> if prompt =~ "<u>q1</u>", do: " the door.", else: "" end
    b = start(model([{"is open?\nOpen is", open}]), [leaving], stay: 2, tidy: 100, known: ["They like tea."])
    for i <- 1..3, do: :ok = Between.turn(b, "q#{i}", "r#{i}", 40 * i)

    assert_receive {Between, ^b, %{"type" => "between.shorter", "data" => data}}, 2000
    assert %{"was" => 120, "is" => is, "carried" => ["Open is the door."]} = data
    assert is < 200
    assert_received {:asked, 0, _, %{"prompt" => prompt}}
    # only what is about to go is asked about
    assert "<s>You are a friend.</s><u>q1</u><r>r1</r><u>(It is quiet" <> _ = prompt

    {slot, prompt} = Between.begin(b, "q4")
    assert slot.id == 1

    assert prompt ==
             "<s>You are a friend.\n\nWhat you know from before:\nThey like tea.\nOpen is the door.</s><u>q2</u><r>r2</r><u>q3</u><r>r3</r><u>q4</u><r>"

    # the next time it is still there
    :ok = Between.turn(b, "q4", "r4", 160)
    assert_receive {Between, ^b, %{"type" => "between.shorter"}}, 2000
    assert {%{known: ["They like tea.", "Open is the door."], turns: [{"q3", _}, {"q4", _}]}, []} = Between.look(b)
  end

  test "in a long silence it may think of what it likes, each time later; a question can be asked by name" do
    silence = q("silence", %{"on" => "silence", "after_seconds" => 0.05})
    b = start(model([{"What?\n", "nothing much"}]), [silence, q("mood", %{"on" => "call"})])
    refute_receive {Between, ^b, _}, 150
    :ok = Between.turn(b, "Hi", "Hi!", 10)
    assert_receive {Between, ^b, %{"data" => %{"question" => "silence"}}}, 2000
    assert_receive {Between, ^b, %{"data" => %{"question" => "silence"}}}, 2000

    :ok = Between.ask(b, "mood")
    assert_receive {Between, ^b, %{"data" => %{"question" => "mood"}}}, 2000
    assert {:error, _} = Between.ask(b, "none")
  end

  test "a model that is away costs the thought and nothing else" do
    dead = for id <- [0, 1], do: %Slot{url: "http://127.0.0.1:1", how: @how, id: id}
    b = start(dead, [q("told", %{})])

    log =
      ExUnit.CaptureLog.capture_log(fn ->
        :ok = Between.turn(b, "a secret", "Oh!", 10)
        Process.sleep(200)
        assert {_, []} = Between.look(b)
      end)

    assert log =~ "a thought did not come"
    refute log =~ "secret"
  end

  test "questions are checked when they are loaded, and those that come with it are well formed" do
    assert %{"told" => _, "leaving" => _} = Question.load!(Application.app_dir(:cascode, "priv/between/questions.json"))

    for {wrong, why} <- [
          {%{"on" => "monday"}, "on is one of"},
          {%{"when" => %{"field" => "x"}}, ""},
          {%{"ask" => [%{"as" => "a"}]}, "ask"},
          {%{"ask" => []}, "what to ask"},
          {%{"then" => %{"note" => "b"}}, "called b"},
          {%{"thn" => %{}}, "no thn"}
        ] do
      assert_raise ArgumentError, ~r/#{why}/, fn -> Question.check!(q("x", wrong)) end
    end

    assert_raise ArgumentError, ~r/one name/, fn -> Question.load!([q("x", %{}), q("x", %{})]) end
  end

  test "quiet: one thing at a time, by rank, and what is broken off is done again" do
    {:ok, quiet} = Quiet.start_link(breath: 20)
    me = self()

    job = fn name, rank ->
      Task.async(fn ->
        Quiet.run(quiet, fn -> send(me, {:begins, name, self()}) && receive(do: (:end -> name)) end, rank)
      end)
    end

    first = job.("first", 5)
    assert_receive {:begins, "first", pid}
    :ok = Quiet.busy(quiet, true)
    refute Process.alive?(pid)
    second = job.("second", 1)
    refute_receive {:begins, _, _}, 60

    :ok = Quiet.busy(quiet, false)
    assert_receive {:begins, "second", pid}
    refute_receive {:begins, _, _}, 40
    send(pid, :end)
    assert Task.await(second) == "second"
    assert_receive {:begins, "first", pid}
    send(pid, :end)
    assert Task.await(first) == "first"

    # who fails is told, and the next one runs
    Process.flag(:trap_exit, true)

    ExUnit.CaptureLog.capture_log(fn ->
      assert {:oops, _} = catch_exit(Quiet.run(quiet, fn -> exit({:oops, 1}) end))
    end)

    assert Quiet.run(quiet, fn -> 7 end) == 7
  end

  test "a server's template is taken apart, also where the model thinks" do
    for {thinks, reply} <- [{"", "<r>"}, {"<think></think>", "<r><think></think>"}] do
      {_, port} =
        HTTP.serve(fn request, socket ->
          assert request.path == "/apply-template"
          body = JSON.decode!(request.body)
          assert body["chat_template_kwargs"] == %{"enable_thinking" => false}
          said = body["messages"]
          marks = %{"system" => "s", "user" => "u", "assistant" => "r"}
          text = Enum.map_join(said, fn m -> "<#{marks[m["role"]]}>#{m["content"]}</#{marks[m["role"]]}>\n" end)
          HTTP.respond(socket, 200, [], JSON.encode!(%{"prompt" => "<bos>" <> text <> "<r>" <> thinks}))
        end)

      {:ok, how} = Slot.how("http://127.0.0.1:#{port}")
      talk = %{Talk.new(how, "S") | turns: [{"a", "b"}]}
      assert Talk.prompt(talk, "c") == "<bos><s>S</s>\n<u>a</u>\n#{reply}b</r>\n<u>c</u>\n#{reply}"
    end
  end
end
