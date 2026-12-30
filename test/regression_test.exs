defmodule Cascode.RegressionTest do
  use ExUnit.Case, async: true
  alias Cascode.{Dynamics, Regression}

  defp random(names), do: Map.new(names, &{&1, :rand.normal()})
  defp dot(a, b), do: Enum.reduce(a, 0.0, fn {k, v}, sum -> sum + v * Map.get(b, k, 0) end)

  test "one feature is what the formula says" do
    r = Regression.new(prior: 2.0, noise: 0.5)
    r = Enum.reduce([{1.0, 3.0}, {2.0, 5.0}], r, fn {x, y}, r -> Regression.learn(r, %{"x" => x}, y) end)
    fit = Regression.fit(r)
    # precision: (1 + 4) / 0.25 + 1/4; mean: (3 + 10) / 0.25 / precision
    precision = 5 / 0.25 + 0.25
    assert_in_delta Regression.weights(fit)["x"], 13 / 0.25 / precision, 1.0e-9
    assert_in_delta Regression.unsure(fit, %{"x" => 3}), 3 / :math.sqrt(precision), 1.0e-9
    assert_in_delta Regression.predict(fit, %{"x" => 2}), 2 * Regression.weights(fit)["x"], 1.0e-9
  end

  test "it finds the weights that made the examples, and is surer the more it saw" do
    :rand.seed(:exsss, {1, 2, 3})
    names = for i <- 1..12, do: "f#{i}"
    real = random(names)

    learn = fn r, n ->
      Enum.reduce(1..n, r, fn _, r ->
        x = random(names)
        Regression.learn(r, x, dot(x, real) + 0.1 * :rand.normal())
      end)
    end

    few = Regression.new(noise: 0.1) |> learn.(6)
    many = learn.(few, 200)
    weights = Regression.weights(Regression.fit(many))
    for n <- names, do: assert_in_delta(weights[n], real[n], 0.05)
    x = random(names)
    assert Regression.unsure(Regression.fit(many), x) < Regression.unsure(Regression.fit(few), x) / 5
    assert many.seen == 206
  end

  test "an example that counts twice is two, one that counts nothing is none" do
    {x, y} = {%{"a" => 1.0, "b" => -0.5}, 0.7}
    r = Regression.new()
    twice = r |> Regression.learn(x, y) |> Regression.learn(x, y) |> Regression.fit() |> Regression.weights()
    double = r |> Regression.learn(x, y, 2.0) |> Regression.fit() |> Regression.weights()
    for k <- ["a", "b"], do: assert_in_delta(twice[k], double[k], 1.0e-12)
    assert %{"a" => +0.0} = r |> Regression.learn(x, y, 0.0) |> Regression.fit() |> Regression.weights()
  end

  test "nothing learned is nothing known" do
    fit = Regression.fit(Regression.new(prior: 0.5))
    assert Regression.predict(fit, %{"a" => 1}) == 0.0
    assert_in_delta Regression.unsure(fit, %{"a" => 3, "b" => 4}), 2.5, 1.0e-12
    assert Regression.weights(fit) == %{}
  end

  test "draws lie around what is known, as far as it is unsure" do
    :rand.seed(:exsss, {4, 5, 6})

    r =
      Enum.reduce(1..20, Regression.new(), fn _, r ->
        x = random(["a", "b"])
        Regression.learn(r, x, dot(x, %{"a" => 1.0, "b" => -1.0}))
      end)

    fit = Regression.fit(r)
    # a feature that was never seen is in it as well
    x = %{"a" => 1.0, "b" => 0.5, "new" => 0.3}
    drawn = for _ <- 1..4000, do: Regression.predict(Regression.draw(fit), x)
    mean = Enum.sum(drawn) / 4000
    sd = :math.sqrt(Enum.sum(Enum.map(drawn, &((&1 - mean) ** 2))) / 4000)
    assert_in_delta mean, Regression.predict(fit, x), 0.03
    assert_in_delta sd, Regression.unsure(fit, x), 0.03
    # the same as long as one draw is asked; and none of it with `far` 0
    one = Regression.draw(fit)
    assert Regression.predict(one, x) == Regression.predict(one, x)
    assert Regression.predict(Regression.draw(fit, 0.0), x) == Regression.predict(fit, x)
  end

  test "several outcomes are learned at once, each by itself" do
    :rand.seed(:exsss, {7, 8, 9})
    xs = for _ <- 1..30, do: random(["a", "b"])

    both =
      Enum.reduce(
        xs,
        Regression.new(of: ["up", "down"]),
        &Regression.learn(&2, &1, %{"up" => &1["a"], "down" => -&1["b"]})
      )

    up = Enum.reduce(xs, Regression.new(), &Regression.learn(&2, &1, &1["a"]))
    x = %{"a" => 0.4, "b" => 1.0}
    both = Regression.predict(Regression.fit(both), x)
    assert_in_delta both["up"], Regression.predict(Regression.fit(up), x), 1.0e-9
    assert both["down"] < -0.8
  end

  test "what an action does is learned, also where it depends on what was" do
    :rand.seed(:exsss, {1, 1, 1})
    # "in" fills up what is missing, "turn" adds what it is turned by, "talk" does nothing
    step = fn from, action ->
      %{
        "loud" => from["loud"] + 0.5 * Map.get(action, "in", 0) * (1 - from["loud"]),
        "bright" => from["bright"] + Map.get(action, "turn", 0)
      }
    end

    some = fn ->
      from = %{"loud" => :rand.uniform(), "bright" => :rand.uniform()}

      {from,
       Enum.random([%{"in" => 1}, %{"turn" => :rand.uniform() - 0.5}, %{"talk" => 1}, %{"in" => 1, "turn" => 0.2}])}
    end

    d = Dynamics.new(of: ["loud", "bright"], depends: ["in"], noise: 0.05)
    assert Dynamics.predict(d, %{"loud" => 0.2, "bright" => 0.3}, %{"in" => 1}) == %{"loud" => 0.2, "bright" => 0.3}
    assert Dynamics.checked(d) == %{n: 0, all: nil, each: %{}}

    d =
      Enum.reduce(1..8, d, fn _, d ->
        1..10
        |> Enum.reduce(d, fn _, d ->
          {from, action} = some.()
          Dynamics.saw(d, from, action, step.(from, action))
        end)
        |> Dynamics.fit()
      end)

    said = Dynamics.predict(d, %{"loud" => 0.2, "bright" => 0.3}, %{"in" => 1, "turn" => -0.1})
    assert_in_delta said["loud"], 0.6, 0.03
    assert_in_delta said["bright"], 0.2, 0.03
    assert %{n: 70, all: all, each: %{"loud" => loud}} = Dynamics.checked(d)
    assert all > 0.9 and loud > 0.9
    # never done: nothing changes, or little
    assert_in_delta Dynamics.predict(d, %{"loud" => 0.5, "bright" => 0.5}, %{"dance" => 1})["loud"], 0.5, 0.05
  end
end
