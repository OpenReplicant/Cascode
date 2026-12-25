defmodule Cascode.PatchTest do
  use ExUnit.Case, async: true
  alias Cascode.Patch

  defp done(value, op), do: Patch.apply(value, [op])

  test "adds, removes, replaces, moves, copies and tests, as RFC 6902 has it" do
    assert done(%{"a" => [1, 3]}, %{"op" => "add", "path" => "/a/1", "value" => 2}) == {:ok, %{"a" => [1, 2, 3]}}
    assert done(%{"a" => [1]}, %{"op" => "add", "path" => "/a/-", "value" => nil}) == {:ok, %{"a" => [1, nil]}}
    assert done(%{"a" => 1}, %{"op" => "add", "path" => "/b", "value" => %{}}) == {:ok, %{"a" => 1, "b" => %{}}}
    assert done(%{"a" => [1, 2]}, %{"op" => "remove", "path" => "/a/0"}) == {:ok, %{"a" => [2]}}

    assert done(%{"a" => %{"b" => 1}}, %{"op" => "replace", "path" => "/a/b", "value" => 2}) ==
             {:ok, %{"a" => %{"b" => 2}}}

    assert done(%{"a" => 1}, %{"op" => "replace", "path" => "", "value" => []}) == {:ok, []}
    assert done([1, 2, 3], %{"op" => "move", "from" => "/2", "path" => "/0"}) == {:ok, [3, 1, 2]}
    assert done(%{"a" => 1}, %{"op" => "copy", "from" => "/a", "path" => "/b"}) == {:ok, %{"a" => 1, "b" => 1}}
    assert done(%{"a" => 1}, %{"op" => "test", "path" => "/a", "value" => 1}) == {:ok, %{"a" => 1}}
  end

  test "a name may hold a slash or a tilde" do
    path = Patch.pointer(["a/b", "c~d", 0])
    assert path == "/a~1b/c~0d/0"
    assert Patch.get(%{"a/b" => %{"c~d" => ["x"]}}, path) == {:ok, "x"}
  end

  test "all of it is done or none, and the step that cannot be done is named" do
    ops = [%{"op" => "add", "path" => "/b", "value" => 1}, %{"op" => "remove", "path" => "/c"}]
    assert Patch.apply(%{}, ops) == {:error, "step 2: there is nothing at /c"}

    for {op, why} <- [
          {%{"op" => "replace", "path" => "/x", "value" => 1}, "there is nothing at /x"},
          {%{"op" => "add", "path" => "/a/3", "value" => 1}, "there is nothing at /a/3"},
          {%{"op" => "add", "path" => "/a/01", "value" => 1}, "there is nothing at /a/01"},
          {%{"op" => "add", "path" => "/a/b/c", "value" => 1}, "there is nothing at /a/b/c"},
          {%{"op" => "move", "from" => "/a", "path" => "/a/0"}, "/a cannot be moved into itself"},
          {%{"op" => "test", "path" => "/a", "value" => 1}, "/a is not that value"},
          {%{"op" => "add", "path" => "a", "value" => 1}, "a path is empty or begins with /"},
          {%{"op" => "add", "path" => "/a"}, "add needs a path and a value"},
          {%{"op" => "burn"}, "op is add"},
          {"x", "op is add"}
        ] do
      assert {:error, said} = Patch.apply(%{"a" => [1]}, [op])
      assert said =~ why
    end

    assert {:error, "a patch is a list of steps"} = Patch.apply(%{}, %{})
  end
end
