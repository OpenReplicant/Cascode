defmodule Cascode.RuleMatchTest do
  use ExUnit.Case, async: true
  import Cascode.Tier.RuleMatch, only: [matches?: 2]

  @input %{"order" => %{"status" => "late", "days" => 4}, "vip" => true}

  test "conditions as in Python Cascode's situation rules" do
    assert matches?(@input, %{"field" => "order.status", "eq" => "late"})
    assert matches?(@input, %{"field" => "order.status", "ne" => "lost"})
    assert matches?(@input, %{"field" => "order.status", "in" => ["late", "lost"]})
    assert matches?(@input, %{"field" => "order.days", "gt" => 3})
    refute matches?(@input, %{"field" => "order.days", "lt" => 3})
    refute matches?(@input, %{"field" => "order.status", "gt" => 3})
    assert matches?(@input, %{"field" => "order.note", "exists" => false})
    refute matches?(@input, %{"field" => "order.note", "eq" => nil})

    assert matches?(@input, %{
             "all" => [%{"field" => "vip", "eq" => true}, %{"not" => %{"field" => "order.days", "eq" => 1}}]
           })

    assert matches?(@input, %{"any" => [%{"field" => "vip", "eq" => false}, %{"field" => "order.days", "eq" => 4}]})
    assert_raise ArgumentError, fn -> matches?(@input, %{"field" => "vip"}) end
  end

  test "a rule needs a condition and an action" do
    assert_raise ArgumentError, fn -> Cascode.Tier.RuleMatch.init([rules: [%{"action" => "x"}]], nil) end
  end
end
