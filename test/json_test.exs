defmodule Cascode.JSONTest do
  use ExUnit.Case, async: true
  alias Cascode.JSON

  test "round-trips the shapes a ledger line holds" do
    v = %{
      "a" => [1, -2, 3.5, 1.0e-7, true, false, nil],
      "s" => "quote \" slash \\ newline \n tab \t ctrl \u0001 é 漢 😀",
      "nested" => %{"empty" => %{}, "list" => []}
    }

    assert JSON.decode!(JSON.encode!(v)) == v
  end

  test "atom keys and values encode as strings, keys sorted" do
    assert JSON.encode!(%{b: :x, a: 1}) == ~s({"a":1,"b":"x"})
  end

  test "decodes escapes, surrogate pairs and exponents" do
    assert JSON.decode!(~S({"x": "\u00e9\ud83d\ude00\/", "n": 1e2, "m": -0.5E-1})) == %{
             "x" => "é😀/",
             "n" => 100.0,
             "m" => -0.05
           }
  end

  test "rejects malformed input" do
    for bad <- [~s({"a":1), ~s({"a" 1}), ~s([1,]), ~s("unterminated), ~s({"a":1} x), "01x", ""] do
      assert {:error, _} = JSON.decode(bad), bad
    end
  end

  test "refuses terms JSON cannot hold" do
    assert_raise ArgumentError, fn -> JSON.encode!({:tuple}) end
    assert_raise ArgumentError, fn -> JSON.encode!(%{1 => 2}) end
  end
end
