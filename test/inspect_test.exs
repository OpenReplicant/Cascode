defmodule Cascode.InspectTest do
  use ExUnit.Case, async: true

  test "a loop shows nothing of its tiers, which hold keys" do
    tier =
      {Cascode.Tier.System2,
       gateway: "http://127.0.0.1:1/v1", api_key: "k3y-one", private_key: "k3y-two", model: "m/x", local: ["m"]}

    {:ok, loop} = Cascode.new(ledger_path: :memory, tiers: [tier])
    refute inspect(loop, limit: :infinity) =~ "k3y"
    Cascode.close(loop)
  end

  test "an option that is wrong is named, and nothing else of what was given is quoted" do
    tier = [gateway: "http://127.0.0.1:1/v1", api_key: "k3y-one", private_key: "k3y-two", model: "m/x"]

    for {more, why} <- [{[model: "m/y"], ":model"}, {[modle: "m/y"], ":modle"}] do
      e =
        assert_raise ArgumentError, fn ->
          Cascode.new(ledger_path: :memory, tiers: [{Cascode.Tier.System2, tier ++ more}])
        end

      assert e.message =~ why
      refute e.message =~ "k3y"
    end

    e = assert_raise ArgumentError, fn -> Cascode.new(tiers: [{Cascode.Tier.System2, tier}]) end
    assert e.message =~ ":ledger_path" and not (e.message =~ "k3y")
  end
end
