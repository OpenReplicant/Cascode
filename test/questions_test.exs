defmodule Cascode.QuestionsTest do
  use ExUnit.Case, async: true
  alias Cascode.{Questions, Situations}

  defp field(name, op, value), do: %{"field" => name, op => value}

  defp start(questions, opts \\ []) do
    pid = start_supervised!({Questions, [questions: questions] ++ opts})
    :ok = Questions.subscribe(pid)
    pid
  end

  # everything that was told of an event
  defp all(event, told \\ []) do
    receive do
      {Questions, _, %{"what" => "settled", "event" => ^event}} -> Enum.reverse(told)
      {Questions, _, %{"event" => ^event} = t} -> all(event, [t | told])
    after
      2_000 -> flunk("event #{event} never settled")
    end
  end

  defp which(told, what), do: for(%{"what" => ^what, "question" => q} <- told, do: q)

  test "answers wake other questions, and what no pattern asks for stays asleep" do
    me = self()

    ask = fn name, features, _ ->
      send(me, {:asking, name, features})
      {:ok, %{"who" => "friend"}}
    end

    pid =
      start(
        %{
          "desk" => %{"when" => field("app", "eq", "editor"), "gives" => %{"at_desk" => true}},
          "who" => %{"when" => %{"all" => [field("at_desk", "eq", true), field("camera.people", "gt", 1)]}},
          "never" => %{"when" => field("app", "eq", "game")}
        },
        ask: ask
      )

    {:ok, event} = Questions.tell(pid, %{"app" => "editor", "camera.people" => 2})
    told = all(event)
    assert which(told, "asked") == ["who"]
    assert_received {:asking, "who", %{"at_desk" => true, "camera.people" => 2}}
    assert %{"who" => "friend", "at_desk" => true} = Questions.features(pid)

    # the same again wakes nobody; what a rule said goes with what it was said for
    {:ok, event} = Questions.tell(pid, %{"app" => "editor"})
    assert all(event) == []
    {:ok, event} = Questions.tell(pid, %{"app" => nil})
    assert which(all(event), "asked") == []
    refute is_map_key(Questions.features(pid), "at_desk")
  end

  test "of what shares a lane the most gain for its time goes first, and what cannot be done in time is not begun" do
    ask = fn name, _, _ ->
      Process.sleep(60)
      {:ok, %{("answer." <> name) => true}}
    end

    q = &Map.merge(%{"when" => field("heard", "exists", true), "lane" => "gpu", "cost_ms" => 60}, &1)

    pid =
      start(%{"little" => q.(%{}), "much" => q.(%{"worth" => 5}), "slow" => q.(%{"worth" => 9, "cost_ms" => 5_000})},
        ask: ask,
        lanes: %{"gpu" => 1}
      )

    {:ok, event} = Questions.tell(pid, %{"heard" => "hello"}, budget_ms: 1_000)
    told = all(event)
    assert which(told, "asked") == ["much", "little"]
    assert which(told, "late") == ["slow"]
  end

  test "what takes longer than is left is stopped, and asked again with the next event" do
    me = self()

    ask = fn _, _, _ ->
      send(me, {:me, self()})
      Process.sleep(:infinity)
    end

    pid = start(%{"q" => %{"when" => field("a", "exists", true), "cost_ms" => 10}}, ask: ask)
    {:ok, event} = Questions.tell(pid, %{"a" => 1}, budget_ms: 50)
    assert which(all(event), "late") == ["q"]
    assert_received {:me, asked}
    refute Process.alive?(asked)
    assert %{"q" => %{"late" => 1}} = Questions.record(pid)
  end

  test "one that fails is told of, and the rest goes on" do
    ask = fn
      "bad", _, _ -> exit(:shutdown)
      "good", _, _ -> {:ok, %{"ok" => true}}
    end

    pid =
      start(%{"bad" => %{"when" => field("a", "exists", true)}, "good" => %{"when" => field("a", "exists", true)}},
        ask: ask
      )

    {:ok, event} = Questions.tell(pid, %{"a" => 1})
    told = all(event)
    assert which(told, "failed") == ["bad"]
    assert which(told, "answered") == ["good"]
  end

  test "silence is noticed, and only when nothing came meanwhile" do
    pid =
      start(%{"silence" => %{"when" => field("heard", "exists", true), "for_ms" => 80, "gives" => %{"quiet" => true}}})

    Questions.tell(pid, %{"heard" => 1})
    Process.sleep(40)
    Questions.tell(pid, %{"heard" => 2})
    Process.sleep(55)
    refute is_map_key(Questions.features(pid), "quiet")
    assert_receive {Questions, _, %{"what" => "told", "features" => %{"quiet" => true}}}, 500
    Questions.tell(pid, %{"heard" => 3})
    refute is_map_key(Questions.features(pid), "quiet")
  end

  test "questions that wake each other end" do
    ask = fn name, f, _ -> {:ok, %{if(name == "a", do: "b", else: "a") => (f[name] || 0) + 1}} end

    pid =
      start(%{"a" => %{"when" => field("a", "exists", true)}, "b" => %{"when" => field("b", "exists", true)}},
        ask: ask,
        deep: 4
      )

    {:ok, event} = Questions.tell(pid, %{"a" => 1})
    told = all(event)
    assert length(which(told, "asked")) == 4
    assert length(which(told, "deep")) == 1
  end

  test "what changed while it was asked is asked again" do
    me = self()

    ask = fn _, %{"a" => a}, _ ->
      send(me, {:asked, a, self()})
      receive(do: (:go -> {:ok, %{"b" => a}}))
    end

    pid = start(%{"q" => %{"when" => field("a", "exists", true)}}, ask: ask)
    Questions.tell(pid, %{"a" => 1})
    assert_receive {:asked, 1, first}
    Questions.tell(pid, %{"a" => 2})
    send(first, :go)
    assert_receive {:asked, 2, second}
    send(second, :go)
    assert_receive {Questions, _, %{"what" => "answered", "features" => %{"b" => 2}}}
  end

  test "questions are exchanged while it runs, and wrong ones are refused" do
    pid = start(%{"old" => %{"when" => field("a", "eq", 1), "gives" => %{"old" => true}}})
    Questions.tell(pid, %{"a" => 1})
    :ok = Questions.questions(pid, %{"new" => %{"when" => field("a", "eq", 1), "gives" => %{"new" => true}}})
    assert Questions.features(pid) == %{"a" => 1, "new" => true}

    for bad <- [%{}, %{"when" => field("a", "eq", 1)}, %{"when" => field("a", "eq", 1), "gives" => %{}, "lane" => "x"}] do
      assert_raise ArgumentError, fn -> Questions.check!(%{"q" => bad}) end
    end
  end

  @situations %{
    "work" => %{"about" => "at work", "manner" => "Be short.", "set" => %{"interrupt" => 0.0}},
    "play" => %{"about" => "off work", "set" => %{"interrupt" => 1.0}, "apart" => ["work"]},
    "company" => %{"about" => "someone can hear", "deny" => ["private"]}
  }

  defp situated(opts \\ []) do
    start(
      %{
        "editor" => %{"when" => field("app", "eq", "editor"), "gives" => %{"says.editor" => %{"work" => 0.9}}},
        "voices" => %{"when" => field("voices", "gt", 1), "gives" => %{"says.voices" => %{"company" => 0.7}}},
        "game" => %{"when" => field("game", "eq", true), "gives" => %{"says.game" => %{"play" => 0.95}}},
        "which" => %{"when" => field("situation.clash", "exists", true), "gives" => %{"ask_them" => true}}
      },
      then: {Situations, Situations.new(@situations, opts)}
    )
  end

  test "several situations at once, and what they change" do
    pid = situated()
    assert Situations.allowed?(pid, "private") == false
    pid2 = Situations.new(%{"company" => %{"prior" => 0.05, "deny" => ["private"]}})
    assert Situations.allowed?(pid2, "private")

    Questions.tell(pid, %{"app" => "editor", "voices" => 2})
    %{"work" => work, "company" => company, "play" => play} = Situations.now_likely(pid)
    assert work > 0.6 and company > 0.3 and play < 0.3
    assert Situations.line(pid) == "Situation: at work (likely). Be short."
    assert Situations.setting(pid, "interrupt", 0.5) < 0.4
  end

  test "two that do not go together wake a question" do
    pid = situated()
    Questions.tell(pid, %{"app" => "editor"})
    refute is_map_key(Questions.features(pid), "ask_them")
    Questions.tell(pid, %{"game" => true})
    assert %{"situation.clash" => "play+work", "ask_them" => true} = Questions.features(pid)
    Questions.tell(pid, %{"game" => nil, "app" => "music"})
    # it lingers
    assert Situations.now_likely(pid)["play"] > 0.5
  end

  test "it fades" do
    pid = situated(half_life_ms: 20)
    Questions.tell(pid, %{"game" => true})
    before = Situations.now_likely(pid)["play"]
    Questions.tell(pid, %{"game" => nil})
    Process.sleep(200)
    assert Situations.now_likely(pid)["play"] < before - 0.3
  end

  test "a correction holds now, and teaches how much a source counts" do
    pid = situated(half_life_ms: 1)
    Questions.tell(pid, %{"game" => true})
    first = Situations.now_likely(pid)["play"]
    for _ <- 1..5, do: Situations.correct(pid, %{"play" => false})
    Process.sleep(30)
    assert Situations.now_likely(pid)["play"] < first - 0.2
    assert Situations.learned(pid)["game>play"] < 1.0
  end
end
