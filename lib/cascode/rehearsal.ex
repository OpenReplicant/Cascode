defmodule Cascode.Rehearsal do
  @moduledoc """
  Chooses between several things to do by trying them where it costs nothing: in a simulation, a copy, a rendering that nobody hears yet.

      Cascode.Rehearsal.best(ways,
        guess: fn way -> how_good_it_looks(way) end,           # cheap, for all of them
        keep: 6, chance: 1,                                    # so many are tried, and one of those whatever its guess
        try: fn way -> {:ok, simulate(way)} end,
        why: fn _way, result -> %{liked: liked(result), safe: safe(result)} end,
        weights: %{liked: 2.0, safe: 1.0})
      #=> {:ok, %{way:, result:, why:, worth:, guess:}, others}

  The worth of a way is the sum of its reasons, each times its weight, so afterwards it can be said why it was taken, and `Cascode.Regression` or `Cascode.Learn` can learn from it. The others are there
  too, best first: what was not done is worth keeping, since what would have come of it is known.

  Options: `:try` and `:why`; `:weights`, by reason, 1.0 for one that is not in it; `:guess`, without which the first ones are kept; `:keep` (all); `:chance` (0), how many of those come from the rest by chance,
  without which a guess that is wrong is never found out; `:always`, says yes for a way that is tried in any case; `:timeout` (30,000 ms). They are tried side by side, each in a process of its own.
  """

  def best(ways, opts) do
    opts =
      Cascode.Options.validate!(opts, [
        :try,
        :why,
        :guess,
        weights: %{},
        keep: :all,
        chance: 0,
        always: nil,
        timeout: 30_000
      ])

    {rehearse, why} = {Cascode.Options.fetch!(opts, :try), Cascode.Options.fetch!(opts, :why)}

    tried =
      ways
      |> kept(opts)
      |> Enum.map(fn {way, guess} -> {way, guess, Task.async(fn -> rehearse.(way) end)} end)
      |> then(fn all -> Enum.zip(all, Task.await_many(Enum.map(all, &elem(&1, 2)), opts[:timeout])) end)
      |> Enum.map(fn {{way, guess, _}, result} ->
        with({:ok, result} <- result, do: {:ok, weighed(way, guess, result, why, opts)})
      end)

    case for({:ok, one} <- tried, do: one) |> Enum.sort_by(&(-&1.worth)) do
      [best | others] -> {:ok, best, others}
      [] -> {:error, Enum.find_value(tried, "there is nothing to choose from", fn {:error, why} -> why end)}
    end
  end

  defp weighed(way, guess, result, why, opts) do
    why = why.(way, result)
    %{way: way, guess: guess, result: result, why: why, worth: worth(why, opts[:weights])}
  end

  @doc "The sum of the reasons, each times its weight."
  def worth(why, weights), do: why |> Enum.map(fn {k, v} -> v * Map.get(weights, k, 1.0) end) |> Enum.sum()

  # those tried in any case, then the best by their guess, then some by chance
  defp kept(ways, opts) do
    ways = for w <- ways, do: {w, opts[:guess] && opts[:guess].(w)}
    {always, rest} = Enum.split_with(ways, fn {w, _} -> opts[:always] && opts[:always].(w) end)
    room = if opts[:keep] == :all, do: length(rest), else: max(opts[:keep] - length(always), 0)
    chance = if room < length(rest), do: min(opts[:chance], room), else: 0
    rest = if opts[:guess], do: Enum.sort_by(rest, &(-elem(&1, 1))), else: rest
    {best, others} = Enum.split(rest, room - chance)
    always ++ best ++ Enum.take_random(others, chance)
  end
end
