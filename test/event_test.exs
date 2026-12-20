defmodule Cascode.EventTest do
  use ExUnit.Case, async: true
  alias Cascode.Event

  test "what an event lacks is filled in; what is not one is refused" do
    assert {:ok, %{"specversion" => "1.0", "id" => id, "time" => time, "type" => "t", "source" => "s"}} =
             Event.check(%{"type" => "t", "source" => "s"})

    assert byte_size(id) > 10
    assert {:ok, _, _} = DateTime.from_iso8601(time)
    assert {:ok, %{"id" => "mine"}} = Event.check(%{"type" => "t", "source" => "s", "id" => "mine"})
    assert {:error, "source must be text"} = Event.check(%{"type" => "t", "source" => ""})
    assert {:error, "specversion must be 1.0"} = Event.check(%{"type" => "t", "source" => "s", "specversion" => "0.3"})
    assert {:error, "attribute names" <> _} = Event.check(%{"type" => "t", "source" => "s", "data_x" => 1})
    assert {:error, "an event is a JSON object"} = Event.check("tick")
  end

  test "the levels see the event without what tells it apart; the ledger has that" do
    e = Event.new("alert", "monitor", %{"cpu" => 0.9}, %{"subject" => "db"})
    assert Event.input(e) == %{"type" => "alert", "source" => "monitor", "subject" => "db", "data" => %{"cpu" => 0.9}}
    assert Map.keys(Event.about(e)) |> Enum.sort() == ~w(id source specversion subject time type)
    assert Event.label(e) == "alert from monitor about db"
    assert Event.input(Event.new("t", "s")) == Event.input(Event.new("t", "s"))
  end
end
