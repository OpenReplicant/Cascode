defmodule Cascode.ProcessTest do
  use ExUnit.Case, async: true

  alias Cascode.{JSON, Process, Skill}
  alias Cascode.Tier.Skills

  @moduletag :tmp_dir
  @dir "test/fixtures/skills/propose-change"
  @input %{"repository" => "shop", "problem" => "the cart adds the tax twice", "private" => true}

  setup_all do
    {:ok, skill} = Skill.load(@dir)
    {:ok, skill: skill}
  end

  # all that acts tells the test what it was given; `more` replaces some of it
  defp opts(more \\ []) do
    me = self()
    tell = fn name, answer -> &(send(me, {name, &1}) && answer) end

    tools = %{
      "check_clean" => tell.(:clean, {:ok, true}),
      "apply_patch" => tell.(:apply, {:ok, nil}),
      "run_checks" => tell.(:check, {:ok, "12 tests, 0 failures"}),
      "open_pull_request" => tell.(:open, {:ok, "https://forge.example/shop/7"})
    }

    {own, more} = Keyword.pop(more, :tools, %{})

    Keyword.merge(
      [
        tools: Map.merge(tools, own),
        implementations: %{"belongs-here" => [run: fn _ -> {:ok, "here"} end, by: "v1"]},
        write: fn task, input -> send(me, {:write, task, input}) && {:ok, "written"} end,
        person: fn question, shown -> send(me, {:person, question, shown}) && "yes" end
      ],
      more
    )
  end

  defp steps(%{"done" => done}), do: Enum.map(done, & &1["step"])

  test "the skill is right, and goes from the problem to the pull request, with a person's yes", %{skill: skill} do
    assert skill.stale == []
    assert {:end, result} = Process.run(skill, @input, opts())
    assert %{"end" => "opened", "output" => %{"address" => "https://forge.example/shop/7"}} = result
    assert steps(result) == ~w(clean cause change apply check words approve open opened)

    # each step is given what it names, and nothing else
    assert_received {:clean, %{"repository" => "shop"} = given} when map_size(given) == 1
    assert_received {:write, "The change" <> _, %{"error" => nil, "problem" => _} = given} when map_size(given) == 2
    assert_received {:person, "Open this" <> _, %{"patch" => "written", "text" => "written", "repository" => "shop"}}
    assert %{"asked" => %{"name" => "belongs-here", "said" => "here", "by" => "v1"}} = Enum.at(result["done"], 1)
  end

  test "not sure goes to someone stronger, with what was done so far", %{skill: skill} do
    unsure = %{"belongs-here" => [run: fn _ -> {:ok, %{"here" => 0.6}} end, cuts: %{"here" => 0.9}]}
    assert {:escalate, over} = Process.run(skill, @input, opts(implementations: unsure))
    assert %{"why" => "belongs-here is not sure", "step" => "cause"} = over
    assert steps(over) == ~w(clean cause)
    # only what the process takes is handed on
    assert over["data"] == %{"repository" => "shop", "problem" => @input["problem"], "error" => nil}

    elsewhere = %{"belongs-here" => [run: fn _ -> {:ok, "elsewhere"} end]}

    assert {:escalate, %{"why" => "the cause is in another repository"}} =
             Process.run(skill, @input, opts(implementations: elsewhere))

    refute_received {:write, _, _}
  end

  test "an error leads where the process says, and is told to the next try", %{skill: skill} do
    {:ok, tries} = Agent.start_link(fn -> 0 end)

    checks = fn _ ->
      if Agent.get_and_update(tries, &{&1, &1 + 1}) == 0, do: {:error, "1 test failed"}, else: {:ok, "green"}
    end

    assert {:end, %{"end" => "opened"} = result} = Process.run(skill, @input, opts(tools: %{"run_checks" => checks}))
    assert steps(result) == ~w(clean cause change apply check change apply check words approve open opened)
    assert_received {:write, "The change" <> _, %{"error" => "1 test failed"}}

    # without a way for it, an error escalates; a crash is an error
    for {bad, why} <- [
          {fn _ -> {:error, "unfinished work"} end, "unfinished work"},
          {fn _ -> raise "boom" end, "boom"},
          {fn _ -> :ok end, "neither"}
        ] do
      assert {:escalate, %{"step" => "clean", "why" => said}} =
               Process.run(skill, @input, opts(tools: %{"check_clean" => bad}))

      assert said =~ why
    end
  end

  test "a limit ends the tries", %{skill: skill} do
    failing = %{"run_checks" => fn _ -> {:error, "still red"} end}
    assert {:escalate, over} = Process.run(skill, @input, opts(tools: failing))

    assert %{"why" => "the checks still fail after three tries", "step" => "stuck", "data" => %{"error" => "still red"}} =
             over

    assert Enum.count(steps(over), &(&1 == "change")) == 3
    refute_received {:person, _, _}

    assert {:escalate, %{"why" => "it took as many steps as it may"}} = Process.run(skill, @input, opts(most: 4))
  end

  test "nothing is done that cannot be undone without a yes", %{skill: skill} do
    assert {:end, %{"end" => "not opened", "output" => %{"patch" => _, "text" => _}}} =
             Process.run(skill, @input, opts(person: fn _, _ -> "no" end))

    for person <- [fn _, _ -> nil end, fn _, _ -> "Yes, but" end, fn _, _ -> raise "away" end],
        do: assert({:escalate, %{"step" => "approve"}} = Process.run(skill, @input, opts(person: person)))

    refute_received {:open, _}
  end

  test "a stale skill does not run, and neither does one that lacks something", %{skill: skill, tmp_dir: tmp} do
    dir = Path.join(tmp, "propose-change")
    File.cp_r!(@dir, dir)
    File.write!(Path.join(dir, "system1/process.json"), "\n", [:append])
    {:ok, changed} = Skill.load(dir)

    assert {:error, {:stale, ["process.json is not the file the manifest lists"]}} =
             Process.run(changed, @input, opts())

    refute_received _

    assert_raise ArgumentError, ~r/what answers belongs-here/, fn ->
      Process.run(skill, @input, opts(implementations: %{}))
    end

    assert_raise ArgumentError, ~r/:person/, fn -> Process.run(skill, @input, opts(person: nil)) end

    assert_raise ArgumentError, ~r/the tool run_checks/, fn ->
      Process.run(skill, @input, opts(tools: %{"run_checks" => nil}))
    end

    assert {:escalate, %{"why" => "the input has no problem"}} = Process.run(skill, %{"repository" => "shop"}, opts())

    # the tier has nothing to decide with here, so its inputs go on
    assert {:ok, %{skills: none}} = Skills.init([dirs: [@dir]], [])
    assert none == %{}
  end

  test "each fault is named with its step", %{skill: skill, tmp_dir: tmp} do
    for {path, value, fault} <- [
          {["start"], "nowhere", ~s(start: there is no step "nowhere")},
          {["input"], ["repository"], "change: problem is not there on every way to it"},
          {["input"], ["repository"], "cause: problem is not there on every way to it"},
          {["steps", "clean", "next"], "nowhere", ~s(clean: next: there is no step "nowhere")},
          {["steps", "clean", "undoable"], nil, "clean: undoable: true or false"},
          {["steps", "clean", "run"], "rm", "clean: a serviceTask has no run"},
          {["steps", "clean", "write"], "x", "clean: it is one of businessRuleTask, endEvent"},
          {["steps", "Clean"], %{"endEvent" => "x"}, "Clean: a name has small letters"},
          {["steps", "cause", "businessRuleTask"], "other", ~s(cause: decisions.json does not hold "other")},
          {["steps", "cause", "next"], %{"here" => "change"}, "cause: no step for the answer elsewhere"},
          {["steps", "cause", "next", "maybe"], "change", "cause: belongs-here never says maybe"},
          {["steps", "extra"], %{"endEvent" => "x"}, "extra: nothing leads to it"},
          {["steps", "change", "loopMaximum"], 0, "change: loopMaximum: a whole number above 0"},
          {["steps", "clean", "used_up"], "stuck", "clean: used_up is for a loopMaximum"},
          # after the last try there is still a way round
          {["steps", "change", "used_up"], "apply", "apply: a way leads back to it that no loopMaximum ends"},
          {["steps", "apply", "next"], "words", "words: checks is not there on every way to it"},
          {["steps", "approve", "next", "no"], "open",
           "open: it cannot be undone, and approve leads to it without a person's yes"},
          {["steps", "words", "next"], "open",
           "open: it cannot be undone, and words leads to it without a person's yes"},
          {["steps", "approve", "input"], ["patch"],
           "approve: the person is not shown repository, text, which open takes"},
          {["steps", "clean", "undoable"], false, "clean: it cannot be undone, so a person's yes comes before it"}
        ] do
      faults = skill.process |> put_in(path, value) |> Process.faults(skill.decisions)
      assert Enum.any?(faults, &String.starts_with?(&1, fault)), "#{fault}: #{inspect(faults)}"
    end

    endless = update_in(skill.process, ["steps", "change"], &Map.drop(&1, ["loopMaximum", "used_up"]))
    assert "change: a way leads back to it that no loopMaximum ends" in Process.faults(endless, skill.decisions)

    for bad <- [
          [],
          %{},
          %{"steps" => []},
          Map.put(skill.process, "run", "x"),
          put_in(skill.process, ["steps", "clean"], "x")
        ],
        do: assert([_ | _] = Process.faults(bad, skill.decisions))

    # and such a skill does not load
    dir = Path.join(tmp, "propose-change")
    File.cp_r!(@dir, dir)
    File.write!(Path.join(dir, "system1/process.json"), JSON.encode!(endless))
    assert {:error, e} = Skill.load(dir)
    assert e =~ "process.json: "
  end
end
