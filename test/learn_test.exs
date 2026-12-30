defmodule Cascode.LearnTest do
  # parameters are set for the whole program
  use ExUnit.Case, async: false
  alias Cascode.{Expect, Learn, Parameter}

  defmodule Memory do
    use Cascode.Parameter
    parameter(:halflife, 60, 5..600, "seconds in which it fades by half")
    parameter(:sure, 0.5, {0.0, 1.0}, "how sure it has to be")
    parameter(:worth, %{"good" => 1.0, "bad" => -1.0}, {-2.0, 2.0}, "what each outcome is worth")
    def halflife, do: param(:halflife)
    def worth, do: param(:worth)
    def say?(p), do: enough?(:sure, p)
  end

  test "a parameter is what the code says until somebody sets it, within its range" do
    assert Memory.halflife() == 60
    assert :ok = Parameter.set(Memory, :halflife, 90)
    assert Memory.halflife() == 90 and Parameter.now(Memory, :halflife) == 90
    assert {:error, "it goes from 5 to 600"} = Parameter.set(Memory, :halflife, 1)
    assert {:error, "it is a whole number"} = Parameter.set(Memory, :halflife, 60.5)
    assert {:error, _} = Parameter.set(Memory, :none, 1)
    :ok = Parameter.reset(Memory, :halflife)
    assert Memory.halflife() == 60

    :ok = Parameter.set(Memory, :worth, %{"bad" => -0.5})
    assert Memory.worth() == %{"good" => 1.0, "bad" => -0.5}
    assert {:error, "it has no ugly"} = Parameter.set(Memory, :worth, %{"ugly" => 1.0})
    Parameter.reset(Memory, :worth)

    assert [%{name: :halflife, least: 5, most: 600, about: "seconds" <> _} | _] = Parameter.of(Memory)
    assert Parameter.of(Enum) == []
    assert Parameter.load(:cascode, %{"Memory.nothing" => 1}) == [{"Memory.nothing", "there is no such parameter"}]
  end

  test "a choice is told to who asked" do
    me = self()
    :ok = Parameter.on_choice(&send(me, &1))
    assert Memory.say?(0.6)
    assert_received %{module: Memory, name: :sure, sure: 0.6, bar: 0.5, did: true}
    :ok = Parameter.on_choice(nil)
    refute Memory.say?(0.4)
    refute_received %{name: :sure}
  end

  defp price do
    fn {sure, right?}, bar ->
      cond do
        right? and sure < bar -> 1.0
        not right? and sure >= bar -> 1.0
        true -> 0.0
      end
    end
  end

  test "a number moves only for a gain on examples that it was not chosen on" do
    # below 0.7 it was wrong, above it was right
    examples = for i <- 0..39, s = 0.5 + i / 80, do: {s, s > 0.7}
    bars = Learn.between(Enum.map(examples, &elem(&1, 0)))
    assert {:new, bar, before, later} = Learn.better(examples, bars, 0.5, price())
    assert_in_delta bar, 0.7, 0.02
    assert before == 17.0 and later <= 2

    assert {:keep, _, _} = Learn.better(Enum.take(examples, 10), bars, 0.5, price())
    # outcomes that have nothing to do with how sure it was
    :rand.seed(:exsss, {1, 2, 3})

    moved =
      Enum.count(1..200, fn _ ->
        noise = for _ <- 1..60, do: {0.5 + :rand.uniform() / 2, :rand.uniform() < 0.5}
        Learn.better(noise, Learn.between(Enum.map(noise, &elem(&1, 0))), 0.5, price()) |> elem(0) == :new
      end)

    # it is 15; judged on the examples that it was chosen on it would be 44
    assert moved <= 25
  end

  test "a change is on trial, and goes back when the old number would have done better" do
    good = for i <- 1..20, do: {0.5 + rem(i, 4) / 10, rem(i, 4) >= 2}
    assert Learn.verdict(Enum.take(good, 3), 0.5, 0.65, price()) == :on_trial
    assert Learn.verdict(good, 0.5, 0.65, price()) == :kept
    assert Learn.verdict(good, 0.65, 0.5, price()) == :taken_back
    # long before there are twenty
    assert Learn.verdict(List.duplicate({0.6, true}, 4), 0.5, 0.65, price()) == :taken_back
  end

  test "what follows is foreseen, and only what foretells it is trusted" do
    :rand.seed(:exsss, {4, 5, 6})
    new = Expect.new([{"they", ["told", "corrected"]}, {"end", ["heard out", "cut off"]}])

    record = fn ->
      they = Enum.random(["told", "corrected"])
      # it follows from what they did nine times of ten, whatever the hour
      follows? = :rand.uniform() < 0.9
      cut? = they == "corrected" == follows?
      %{"hour" => Enum.random(["day", "night"]), "they" => they, "end" => if(cut?, do: "cut off", else: "heard out")}
    end

    e = Enum.reduce(1..300, new, fn _, e -> e |> Expect.came(record.()) |> elem(0) end)
    odds = Expect.odds(e, "end", %{"hour" => "day", "they" => "corrected"})
    assert_in_delta odds["cut off"], 0.9, 0.07
    assert_in_delta odds |> Map.values() |> Enum.sum(), 1.0, 1.0e-9

    assert [{["they"], trust} | _] = Expect.telling(e, "end")
    assert trust > 0.4
    assert %{times: 300, clear?: true, gain: gain} = Expect.score(e, "end")
    assert gain > 0.3
    # nothing foretells what they do
    refute Expect.score(e, "they").clear?
    assert Expect.score(new, "end") == nil

    {_, came} = Expect.came(e, %{"hour" => "day", "they" => "told", "end" => "cut off", "other" => 1})
    assert [%{thing: "end", value: "cut off", p: p}] = Expect.surprises(came, 2.0)
    assert p < 0.25
    # what it does not know is left out
    assert {_, [%{thing: "they"}]} = Expect.came(e, %{"they" => "told", "end" => "sang"})
  end
end
