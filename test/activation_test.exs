defmodule Cascode.Now.ActivationTest do
  use ExUnit.Case, async: true
  alias Cascode.Now.Activation, as: A

  @set A.numbers!()

  defp thing(id), do: %{id: id, name: id, type: "Thing"}
  defp things(n), do: for(i <- 1..n, do: thing("t#{i}"))
  defp of(picture, id), do: if(t = picture[id], do: t.activation, else: 0)

  test "each lighting adds, and none goes past 1" do
    Enum.reduce(1..50, %{}, fn _, before ->
      after_ = A.light(before, [{thing("a"), 0.8}], @set)
      assert of(after_, "a") >= of(before, "a") and of(after_, "a") <= 1
      after_
    end)

    once = A.light(%{}, [{thing("a"), 0.8}], @set)
    assert of(A.light(once, [{thing("a"), 0.1}], @set), "a") > of(once, "a")
  end

  test "the more links, the less for each, and what is passed on is never more than there was" do
    each = fn n -> things(n) |> Enum.map(&{&1, 0.9}) |> A.passed_on(0.8) |> Enum.map(&elem(&1, 1)) end
    assert hd(each.(2)) > hd(each.(3)) and hd(each.(3)) > hd(each.(30))
    for n <- [1, 7, 300], do: assert(Enum.sum(each.(n)) <= 0.8)

    # a link that passes on more gives more, and a thing linked twice is one
    passed =
      A.passed_on([{thing("a"), 0.2}, {thing("b"), 0.9}, {thing("a"), 0.6}], 1.0) |> Map.new(fn {t, a} -> {t.id, a} end)

    assert passed["b"] > passed["a"]
    assert_in_delta passed["a"], 0.6 / 2, 1.0e-9
  end

  test "a thing with very many links lights none of them, and one with few lights them all" do
    lit = fn n -> A.light(%{}, things(n) |> Enum.map(&{&1, 0.9}) |> A.passed_on(1.0), @set) |> map_size() end
    assert lit.(300) == 0
    assert lit.(4) == 4
  end

  test "things fade with each event and with time, until they are gone" do
    lit = A.light(%{}, [{thing("a"), 0.8}], @set)
    assert of(A.fade(lit, :event, @set), "a") < 0.8
    assert of(A.fade(lit, 60_000, @set), "a") < 0.8
    assert A.fade(lit, 0, @set) == lit
    assert Enum.reduce(1..20, lit, fn _, p -> A.fade(p, :event, @set) end) == %{}
    assert A.fade(lit, :timer.hours(24), @set) == %{}
  end

  test "an answer that names a thing every time does not bring it to what one event does" do
    talk =
      Enum.reduce(1..50, %{}, fn _, p -> p |> A.fade(:event, @set) |> A.light([{thing("a"), @set.answer}], @set) end)

    assert of(talk, "a") < @set.event
    assert @set.change < @set.answer
  end

  test "a lighting of very many things fills nothing, and a picture is bounded: the weakest go" do
    assert [{_, 0.8}, {_, 0.8}] = A.divided(things(2), 0.8, @set)
    assert A.light(%{}, A.divided(things(500), 0.8, @set), @set) == %{}

    set = A.numbers!(most: 3)
    lit = A.light(%{}, for({t, i} <- Enum.with_index(things(9), 1), do: {t, i / 10}), set)
    assert ["t9", "t8", "t7"] = lit |> A.sorted() |> Enum.map(& &1.id)
  end

  test "a number that cannot be right is refused" do
    for bad <- [[keep: 1.5], [floor: 0], [half_life: 0], [most: nil]],
        do: assert_raise(ArgumentError, fn -> A.numbers!(bad) end)
  end
end
