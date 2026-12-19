defmodule Cascode.CellTest do
  use ExUnit.Case, async: false
  import Cascode.TestHelpers
  alias Cascode.{Cell, Placement}

  defp name, do: {:cell, System.unique_integer([:positive])}

  test "a cell starts through placement, is reached by name and reports each request" do
    n = name()
    {:ok, pid} = Cell.start(n, Cascode.TestCell, 0)
    assert Placement.whereis(n) == pid
    assert n in Placement.names()
    assert {:via, _, _} = Placement.via(n)
    assert Cell.request(n, "hi") == {:echo, "hi"}
    assert Cell.request(n, :count) == 1
    label = inspect(n)
    eventually(fn -> Enum.any?(Cascode.Observe.recent(), &(&1["kind"] == "cell.request" and &1["cell"] == label)) end)
  end

  test "the spec gets the strict defaults, and a spec without intent and KPIs is refused" do
    n = name()
    {:ok, _} = Cell.start(n, Cascode.TestCell, 0)
    assert %{privacy: :local_only, risk: :high} = Cell.spec(n)
    assert {:error, {:spec_needs_intent_and_kpis, _}} = Cell.check_spec(%{intent: "x"})
    assert {:error, {:bad_privacy, :anywhere}} = Cell.check_spec(%{intent: "x", kpis: %{}, privacy: :anywhere})
  end

  test "a killed cell comes back under the same name; a stopped one does not" do
    n = name()
    {:ok, old} = Cell.start(n, Cascode.TestCell, 5)
    Process.exit(old, :kill)
    new = eventually(fn -> (p = Placement.whereis(n)) && p != old && p end)
    assert Cell.request(n, :count) == 5

    assert :ok = Placement.stop(n)
    refute Process.alive?(new)
    Process.sleep(50)
    assert Placement.whereis(n) == nil
    assert {:error, :not_found} = Placement.stop(n)
  end

  test "a name is held by one cell at a time" do
    n = name()
    {:ok, pid} = Cell.start(n, Cascode.TestCell, 0)
    assert {:error, {:already_started, ^pid}} = Cell.start(n, Cascode.TestCell, 0)
  end
end
