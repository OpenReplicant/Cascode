defmodule Cascode.FastPathTest do
  use ExUnit.Case, async: true
  import ExUnit.CaptureIO
  alias Cascode.FastPath

  # few fields and few values, so that conditions often hold; near misses on purpose (1 and 1.0, null and missing,
  # a value that is a map on one path and a leaf on another, a string that is not UTF-8)
  @paths ["a", "b", "a.b", "a.b.c", "d.e", ""]
  @values [nil, true, false, 0, 1, 1.0, 2.5, -3, "", "x", "late order", "1", [], [1], %{}, %{"b" => 1}]
  @regexes ["late", "(?i)^X$", "\\bord", "", "é"]

  defp pick(l), do: Enum.random(l)

  defp condition(0) do
    case pick(~w(eq ne in gt lt exists matches)) do
      op when op in ["eq", "ne"] -> %{"field" => pick(@paths), op => pick(@values)}
      "in" -> %{"field" => pick(@paths), "in" => Enum.take_random(@values, pick(0..4))}
      "exists" -> %{"field" => pick(@paths), "exists" => pick([true, false])}
      "matches" -> %{"field" => pick(@paths), "matches" => pick(@regexes)}
      op -> %{"field" => pick(@paths), op => pick([0, 1, 1.0, 2.5, -3])}
    end
  end

  defp condition(n) do
    case pick(~w(leaf all any not)) do
      "leaf" -> condition(0)
      "not" -> %{"not" => condition(n - 1)}
      op -> %{op => for(_ <- 1..pick(0..3)//1, do: condition(n - 1))}
    end
  end

  defp leaf, do: pick([%{"abstain" => true}, %{"action" => "a#{pick(1..9)}", "confidence" => pick([0, 0.5, 1])}])
  defp tree(0), do: leaf()

  # a question among the conditions; "never" is an answer that comes and has no branch
  defp tree(n) when rem(n, 3) == 2 do
    arms = for v <- Enum.take_random(["yes", "no", "maybe"], pick(1..3)), into: %{}, do: {v, tree(pick(0..(n - 1)))}
    %{"ask" => pick(["q1", "q2"]), "then" => arms, "else" => tree(n - 1)}
  end

  defp tree(n), do: %{"if" => condition(2), "then" => tree(pick(0..(n - 1))), "else" => tree(n - 1)}

  defp fast_path do
    rules = for _ <- 1..pick(0..5)//1, do: %{"when" => condition(2), "action" => "r#{pick(1..9)}"}
    pick([%{"tree" => tree(pick(0..5))}, %{"rules" => rules}])
  end

  defp value(0), do: pick([<<255>> | @values])

  defp value(n),
    do: pick([value(0), for(k <- Enum.take_random(["a", "b", "c", "d", "e", ""], 4), into: %{}, do: {k, value(n - 1)})])

  defp input, do: for(k <- Enum.take_random(["a", "b", "d", ""], pick(0..4)), into: %{}, do: {k, value(2)})

  test "compiled decides exactly like interpreted, on random fast-paths and inputs" do
    :rand.seed(:exsss, {3, 1, 4})

    seen =
      for _ <- 1..300, data = fast_path(), compiled = FastPath.compile(data), _ <- 1..60 do
        input = input()
        said = Map.new(["q1", "q2"], &{&1, pick([nil, "yes", "no", "maybe", "never"])})
        ask = &{said[&1], %{"operator" => &1}}
        {answer, asked} = expected = data |> FastPath.interpret(input) |> FastPath.finish(ask)
        assert compiled |> FastPath.decide(input) |> FastPath.finish(ask) === expected, inspect({data, input})
        if asked != [], do: send(self(), :asked)
        answer
      end

    # the comparison means something only if both outcomes are common
    abstained = Enum.count(seen, &(&1 == :abstain))
    assert abstained > 3000 and length(seen) - abstained > 3000
    {:messages, messages} = Process.info(self(), :messages)
    assert Enum.count(messages, &(&1 == :asked)) > 1000
  end

  test "compiling prints nothing, and equal fast-paths share a module" do
    data = %{"rules" => [%{"when" => %{"all" => []}, "action" => "x"}, %{"when" => %{"any" => []}, "action" => "y"}]}
    assert capture_io(:stderr, fn -> send(self(), FastPath.compile(data)) end) == ""
    assert_received %FastPath{} = compiled
    assert FastPath.compile(data) == compiled
    assert FastPath.decide(compiled, %{}) == {:answer, "x", 1.0}
    refute FastPath.compile(%{"rules" => []}).module == compiled.module
  end

  test "many processes may compile one fast-path at once" do
    data = %{
      "tree" => %{"if" => %{"field" => "n", "gt" => 41}, "then" => %{"action" => "x"}, "else" => %{"abstain" => true}}
    }

    results = 1..20 |> Enum.map(fn _ -> Task.async(fn -> FastPath.decide(FastPath.compile(data), %{"n" => 42}) end) end)

    assert results |> Task.await_many() |> Enum.uniq() == [{:answer, "x", 1.0}]
  end

  test "malformed data is refused" do
    f = %{"field" => "a", "eq" => 1}
    ok = %{"action" => "x"}

    for bad <- [
          %{},
          %{"rules" => [], "tree" => ok},
          %{"rules" => [%{"when" => f}]},
          %{"rules" => [%{"when" => Map.put(f, "gt", 0), "action" => "x"}]},
          %{"tree" => %{"if" => f, "then" => ok}},
          %{"tree" => %{"action" => "x", "confidence" => 1.5}},
          %{"tree" => %{"action" => 7}},
          %{"tree" => %{"ask" => "q", "then" => %{}, "else" => ok}},
          %{"tree" => %{"ask" => "q", "then" => %{"yes" => ok}}},
          %{"tree" => %{"ask" => "q", "then" => %{"yes" => %{}}, "else" => ok}},
          %{"rules" => [%{"when" => %{"ask" => "q"}, "action" => "x"}]},
          %{"tree" => %{"if" => %{"field" => "a", "matches" => "("}, "then" => ok, "else" => ok}},
          %{"tree" => %{"if" => %{"field" => "a", "gt" => "1"}, "then" => ok, "else" => ok}},
          %{"tree" => %{"if" => %{"field" => "a", "like" => "b"}, "then" => ok, "else" => ok}}
        ],
        do: assert_raise(ArgumentError, fn -> FastPath.compile(bad) end)
  end
end
