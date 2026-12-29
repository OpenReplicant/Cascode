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
end
