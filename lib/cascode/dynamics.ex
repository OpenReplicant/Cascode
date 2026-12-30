defmodule Cascode.Dynamics do
  @moduledoc """
  What an action does to what is measured, learned from what was, what was done and what came of it (a forward model). So many things to do can be weighed before one is tried.

      d = Cascode.Dynamics.new(of: ["loud", "bright"])
      d = Cascode.Dynamics.saw(d, %{"loud" => 0.6, "bright" => 0.2}, %{"open the filter" => 0.3}, %{"loud" => 0.6, "bright" => 0.5})
      d = Cascode.Dynamics.fit(d)
      Cascode.Dynamics.predict(d, %{"loud" => 0.5, "bright" => 0.3}, %{"open the filter" => 0.2})
      Cascode.Dynamics.checked(d)

  A state is a number for each measure, from about 0 to 1. An action is one or several things done, each with how much of it (1 when there is no more or less). What is learned is the change:
  `Cascode.Regression` over what was done, what was so before, and, for the actions in `:depends`, both together: how much louder it gets when something comes in depends on how loud it is.

  It is asked before it learns: `saw/5` first says with the last `fit/1` what would come, so `checked/1` tells how much better that is than to say that nothing changes. What it says of a thing that
  was never done is that nothing changes. For several steps ahead, predict from what was predicted; how far that holds is for a trial to say.

  Options of `new/1`: `:of`, the measures; `:depends`, a list of actions or a function that says yes for one; `:prior` (0.3) and `:noise` (0.5) as in `Cascode.Regression`.
  """
  alias Cascode.Regression

  @enforce_keys [:of, :sums]
  defstruct [:of, :sums, :fit, depends: [], n: 0, still: %{}, wrong: %{}]

  def new(opts) do
    opts = Cascode.Options.validate!(opts, [:of, depends: [], prior: 0.3, noise: 0.5])
    of = Cascode.Options.fetch!(opts, :of)
    %__MODULE__{of: of, depends: opts[:depends], sums: Regression.new(of: of, prior: opts[:prior], noise: opts[:noise])}
  end

  @doc "From the state `from`, `action` was done and `to` came of it. It is known to `predict/3` after the next `fit/1`."
  def saw(d, from, action, to, weight \\ 1.0) do
    change = Map.new(d.of, &{&1, to[&1] - from[&1]})
    d = if d.fit, do: guessed(d, change, Regression.predict(d.fit, features(d, from, action))), else: d
    %{d | sums: Regression.learn(d.sums, features(d, from, action), change, weight)}
  end

  defp guessed(d, change, said) do
    add = fn had, off -> Map.new(d.of, &{&1, Map.get(had, &1, 0.0) + off.(&1) ** 2}) end
    %{d | n: d.n + 1, still: add.(d.still, &change[&1]), wrong: add.(d.wrong, &(change[&1] - said[&1]))}
  end

  @doc "Takes in what it saw since the last time. See `Cascode.Regression.fit/1` for how long that takes."
  def fit(d), do: %{d | fit: Regression.fit(d.sums)}

  @doc "What will be so after `action`."
  def predict(%{fit: nil} = d, from, _), do: Map.take(from, d.of)

  def predict(d, from, action) do
    change = Regression.predict(d.fit, features(d, from, action))
    Map.new(d.of, &{&1, from[&1] + change[&1]})
  end

  @doc """
  How good it was before it knew: `%{n, all, each}`. `n` is how many times it was asked, `each` how much of the squared error of "nothing changes" is gone, for each measure (1.0 all, 0.0 no better,
  below 0 worse), and `all` that for all of them together. nil where nothing ever changed.
  """
  def checked(d) do
    gone = fn still, wrong -> if still > 0, do: 1 - wrong / still end
    sum = &(&1 |> Map.values() |> Enum.sum())

    %{
      n: d.n,
      all: gone.(sum.(d.still), sum.(d.wrong)),
      each: Map.new(d.still, fn {k, v} -> {k, gone.(v, d.wrong[k])} end)
    }
  end

  defp features(d, from, action) do
    was = for k <- d.of, do: {{:was, k}, from[k]}
    done = for {a, v} <- action, do: {{:done, a}, v}
    both = for {a, v} <- action, depends?(d.depends, a), k <- d.of, do: {{:done, a, k}, v * from[k]}
    Map.new([{:always, 1.0} | was ++ done ++ both])
  end

  defp depends?(list, a) when is_list(list), do: a in list
  defp depends?(fun, a), do: fun.(a)
end
