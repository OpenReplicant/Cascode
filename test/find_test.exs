defmodule Cascode.System2.FindTest do
  use ExUnit.Case, async: true
  alias Cascode.System2.Find

  setup do
    dir = Path.join(System.tmp_dir!(), "find-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)

    {:ok,
     search: fn files, text, max ->
       files = for {path, all} <- files, do: {tap(Path.join(dir, path), &File.write!(&1, all)), path}
       Find.search(files, text, max)
     end}
  end

  test "the place that holds most of the words comes first, with what stands next to it", %{search: search} do
    files = [{"a.md", "the port\n\nof Boston"}, {"b.yaml", "web:\n  DESKTOP_PORT: 8100\n  # the default\n"}]
    found = search.(files, "desktop port default", 2000)

    assert ["b.yaml-1- web:", "b.yaml:2:   DESKTOP_PORT: 8100", "b.yaml-3-   # the default", "a.md:1: the port"] =
             String.split(found, "\n")
  end

  test "how much is shown is a setting, and a setting that there is not is refused", %{search: _} do
    file = Path.join(System.tmp_dir!(), "find-settings-#{System.unique_integer([:positive])}")
    on_exit(fn -> File.rm(file) end)
    File.write!(file, Enum.map_join(1..20, "\n\n\n", &"port #{&1}"))

    count = fn opts ->
      [{file, "a"}] |> Find.search("port", 5000, opts) |> String.split("\n") |> Enum.count(&(&1 =~ "port"))
    end

    assert count.([]) == 14
    assert count.(places: 3) == 3
    assert_raise ArgumentError, fn -> count.(place: 3) end
  end

  test "a word counts where a word begins, whatever its capitals", %{search: search} do
    assert search.([{"a", "a report\nimportant"}], "port", 2000) == nil
    assert search.([{"a", "PORTS"}], "port", 2000) == "a:1: PORTS"
    assert search.([{"a", "Überblick"}], "überblick", 2000) == "a:1: Überblick"
  end

  test "a rare word is worth more than a common one, and one that nothing holds is said", %{search: search} do
    files = [{"a", String.duplicate("the plan\n\n\n", 30) <> "redis"}]
    assert "[nothing holds: zebra]\na:91: redis" <> _ = search.(files, "the redis zebra", 2000)
  end

  test "of a long line only the parts that hold the words, each after the line's start", %{search: search} do
    row =
      "| S-7 | the first words of a row | " <>
        String.duplicate("filler é ", 300) <> "the answer is blue " <> String.duplicate("more ", 300)

    found = search.([{"t.md", "head\n" <> row}], "answer blue", 4000)
    assert "t.md:2: | S-7 | the first words" <> _ = found
    assert found =~ "the answer is blue"
    assert String.length(found) < 800
  end

  test "one file does not fill the answer, and the answer keeps to its size", %{search: search} do
    files = [{"a", String.duplicate("blue sky\n\n\n", 40)}, {"z", "a blue one"}]
    found = search.(files, "blue sky", 3000)
    assert found =~ "z:1: a blue one"
    assert found =~ "more lines hold some of it"
    assert String.length(search.(files, "blue sky", 400)) <= 400
  end

  test "signs in the words are only signs, and no word is no search", %{search: search} do
    assert search.([{"a", "x = f(1) + .env*"}], "f(1 [x .*", 2000) =~ "a:1: x = f(1)"
    assert search.([{"a", "x"}], " ( | ", 2000) == :none
    assert search.([{"a", <<255, "x">>}], "x", 2000) == nil
  end
end
