defmodule Cascode.Event.FilterTest do
  use ExUnit.Case, async: true
  alias Cascode.Event.Filter

  @event %{"type" => "com.github.push", "source" => "github", "subject" => "https://github.com/cloudevents/spec"}

  test "the six dialects of the CloudEvents Subscriptions API, as its examples have them" do
    assert Filter.matches?(%{"exact" => %{"type" => "com.github.push", "subject" => @event["subject"]}}, @event)

    assert Filter.matches?(
             %{"prefix" => %{"type" => "com.github.", "subject" => "https://github.com/cloudevents"}},
             @event
           )

    assert Filter.matches?(%{"suffix" => %{"type" => ".push", "subject" => "/cloudevents/spec"}}, @event)
    refute Filter.matches?(%{"exact" => %{"type" => "com.github"}}, @event)

    assert Filter.matches?(
             %{"all" => [%{"exact" => %{"type" => "com.github.push"}}, %{"exact" => %{"source" => "github"}}]},
             @event
           )

    refute Filter.matches?(
             %{"all" => [%{"exact" => %{"type" => "com.github.push"}}, %{"exact" => %{"source" => "x"}}]},
             @event
           )

    assert Filter.matches?(%{"any" => [%{"exact" => %{"source" => "x"}}, %{"suffix" => %{"type" => "push"}}]}, @event)
    assert Filter.matches?(%{"not" => %{"exact" => %{"source" => "x"}}}, @event)
    # an attribute the event does not have matches nothing; a list is all of them; nil is everything
    refute Filter.matches?(%{"exact" => %{"dataschema" => "x"}}, @event)
    refute Filter.matches?([%{"exact" => %{"source" => "github"}}, %{"exact" => %{"type" => "x"}}], @event)
    assert Filter.matches?(nil, @event)
  end

  test "what is not a filter is refused, with why" do
    assert {:ok, _} = Filter.check(%{"not" => %{"all" => [%{"exact" => %{"type" => "a"}}]}})
    assert {:ok, _} = Filter.check([%{"prefix" => %{"type" => "a"}}])

    for bad <- [
          %{},
          [],
          %{"exact" => %{}},
          %{"exact" => %{"type" => ""}},
          %{"all" => []},
          %{"sql" => "type = 'a'"},
          %{"exact" => %{"type" => "a"}, "not" => %{"exact" => %{"type" => "b"}}},
          "type",
          %{"any" => [%{"near" => %{}}]}
        ] do
      assert {:error, why} = Filter.check(bad), inspect(bad)
      assert is_binary(why)
    end
  end
end
