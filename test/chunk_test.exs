defmodule Cascode.ChunkTest do
  use ExUnit.Case, async: true
  alias Cascode.{Chunk, Rehearsal}

  @pad %{
    "name" => "wide pad",
    "role" => "chords",
    "parameters" => %{"cut" => [400, 3500, 1200], "hits" => [3, 7, 5]},
    "code" => ~S|n("{chords}").euclid({hits:0}, 16).lpf({cut})|
  }

  test "what is wrong with one is said in sentences" do
    assert Chunk.faults(@pad) == []
    assert Chunk.faults(@pad, given: ["chords"], roles: ["chords", "bass"]) == []
    assert ["there is no role chords; there are bass"] = Chunk.faults(@pad, roles: ["bass"])
    assert ["{chords} is no parameter of it, and only {roots} are given"] = Chunk.faults(@pad, given: ["roots"])
    assert ["{wet} is not used in the code"] = Chunk.faults(put_in(@pad["parameters"]["wet"], [0, 1, 0.5]))
    assert ["cut: 9 is not between 400 and 3500"] = Chunk.faults(put_in(@pad["parameters"]["cut"], [400, 3500, 9]))
    assert ["cut: three numbers" <> _] = Chunk.faults(put_in(@pad["parameters"]["cut"], "high"))
    assert ["cut: the least has to be below the most"] = Chunk.faults(put_in(@pad["parameters"]["cut"], [5, 5, 5]))

    assert ["it needs a name, as a text", "it needs a code, as a text"] =
             Chunk.faults(%{"role" => "bass", "name" => " "})

    assert ["it is a JSON object"] = Chunk.faults("n(0)")
    assert ["parameters are" <> _] = Chunk.faults(%{@pad | "parameters" => [1]})
  end

  test "it is filled with values, and they stay in their ranges" do
    assert Chunk.fill(@pad, Chunk.usual(@pad), %{"chords" => "<0 3>"}) == ~S|n("<0 3>").euclid(5, 16).lpf(1200)|
    assert Chunk.fill(@pad, %{"hits" => 4.6, "cut" => 812.34567}) == ~S|n("{chords}").euclid(5, 16).lpf(812.346)|
    values = Chunk.turn(@pad, Chunk.usual(@pad), "cut", 0.1)
    assert_in_delta values["cut"], 1510, 1.0e-6
    assert Chunk.turn(@pad, values, "cut", 5)["cut"] == 3500
    assert Chunk.turn(@pad, values, "none", 1) == values

    for _ <- 1..50,
        {k, v} <- Chunk.around(@pad, 1.0),
        [low, high, _] = @pad["parameters"][k],
        do: assert(v >= low and v <= high)
  end

  @tag :tmp_dir
  test "files hold them; the later one counts, and what is away is left out", %{tmp_dir: dir} do
    [given, own] = for f <- ["given.json", "own.json"], do: Path.join(dir, f)
    assert Chunk.all([given, own]) == []
    :ok = Chunk.keep(given, @pad)
    :ok = Chunk.keep(given, %{@pad | "name" => "other"})
    :ok = Chunk.keep(own, Map.put(@pad, "from", "a trial"))
    assert [%{"name" => "other"}, %{"name" => "wide pad", "from" => "a trial"}] = Chunk.all([given, own])
    :ok = Chunk.keep(own, Map.put(@pad, "away", true))
    assert [%{"name" => "other"}] = Chunk.all([given, own])
  end

  test "ways are tried and the one with the best reasons is taken" do
    try_one = fn n -> if n == 13, do: {:error, "unlucky"}, else: {:ok, n * 10} end
    why = fn n, result -> %{near: -abs(result - 70), odd: rem(n, 2)} end

    assert {:ok, %{way: 7, result: 70, why: %{near: 0, odd: 1}, worth: 1.0, guess: nil}, others} =
             Rehearsal.best(1..13, try: try_one, why: why)

    assert length(others) == 11
    # with other weights another one: 6 and 8 are as near
    assert {:ok, %{way: way, worth: -10.0}, _} = Rehearsal.best(1..13, try: try_one, why: why, weights: %{odd: -100.0})
    assert way in [6, 8]
    assert {:error, "unlucky"} = Rehearsal.best([13], try: try_one, why: why)
    assert {:error, "there is nothing to choose from"} = Rehearsal.best([], try: try_one, why: why)
  end

  test "a guess says which of many are tried, and chance and `always` have their part" do
    me = self()

    try_one = fn n ->
      send(me, {:tried, n})
      {:ok, n}
    end

    opts = [try: try_one, why: fn _, n -> %{big: n} end, guess: &(&1 * 1.0), keep: 4]

    tried = fn ->
      Stream.repeatedly(fn ->
        receive do
          {:tried, n} -> n
        after
          0 -> nil
        end
      end)
      |> Enum.take_while(& &1)
      |> Enum.sort()
    end

    assert {:ok, %{way: 20, guess: 20.0}, _} = Rehearsal.best(1..20, opts)
    assert tried.() == [17, 18, 19, 20]
    assert {:ok, _, _} = Rehearsal.best(1..20, opts ++ [chance: 1, always: &(&1 == 1)])
    assert [1, other, 19, 20] = tried.()
    assert other in 2..18
  end
end
