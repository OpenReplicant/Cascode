defmodule Cascode.Learn do
  @moduledoc """
  Whether another number would have done better on what really happened.

  An example is something that was chosen and what came of it. A price says what a value would have cost on one example, so anything with a price can be learned the same way. A bar that something
  has to reach, with outcomes that a person or a program gave:

      examples = [{0.42, false}, {0.55, true}, ...]                       # how sure it was, and whether it was right to act
      price = fn {sure, right?}, bar ->
        cond do
          right? and sure < bar -> 1.0        # it would have kept still, and should not have
          not right? and sure >= bar -> 1.0   # it would have acted, and should not have
          true -> 0.0
        end
      end

      Cascode.Learn.better(examples, Cascode.Learn.between(Enum.map(examples, &elem(&1, 0))), 0.5, price)
      #=> {:new, 0.47, cost now, cost then}  or  {:keep, cost now, cost of the best other}

  A new value has to be better on examples that it was not chosen on, and by more than their scatter. Chance still gets through at times: on outcomes that had nothing to do with the number it moved in 15 of 200 trials
  (44 when judged on the examples that it was chosen on). So put it on trial: `verdict/5` says on what came after it whether it is kept or taken
  back. Only what was acted on has an outcome, so a value below the bar that was in force has no examples to speak for it; `between/1` offers none lower than what was seen.

  The outcomes come from outside: a person's word, a test, something counted. **Never from the model whose number it is**, or it learns to please itself.
  """

  @doc """
  Of some options the one that costs least, `price.(example, option)`: `{:new, option, cost now, cost then}` or `{:keep, cost now, cost of the best other}`. Each fifth of the examples is judged by
  the option that is best on the other four; of several as good the first in the list counts, and `now` goes before all. `:least` (20) examples are needed, and the gain has to be `:clear` (1.64) times its scatter.
  """
  def better(examples, options, now, price, opts \\ []) do
    opts = Cascode.Options.validate!(opts, least: 20, clear: 1.64)
    options = Enum.uniq([now | options])
    examples = Enum.with_index(examples, fn e, i -> {e, rem(i, 5)} end)

    # what each option costs in each fifth
    table =
      for o <- options do
        {o, Enum.reduce(examples, %{}, fn {e, f}, m -> Map.update(m, f, price.(e, o) + 0.0, &(&1 + price.(e, o))) end)}
      end

    best = fn without ->
      cost = fn {_, by} ->
        by |> Map.delete(without) |> Map.values() |> Enum.sum() |> Kernel.+(0.0) |> Float.round(6)
      end

      table |> Enum.min_by(cost) |> elem(0)
    end

    of = Map.new(0..4, &{&1, best.(&1)})
    gains = for {e, f} <- examples, do: price.(e, now) - price.(e, of[f])
    before = examples |> Enum.map(fn {e, _} -> price.(e, now) end) |> Enum.sum()
    later = before - Enum.sum(gains)
    value = best.(nil)

    if value != now and length(examples) >= opts[:least] and clear?(gains, opts[:clear]),
      do: {:new, value, before, later},
      else: {:keep, before, later}
  end

  @doc """
  On the examples since `now` took the place of `old`: `:kept`, `:taken_back`, or `:on_trial` while there are too few. It goes back as soon as it is clearly worse, and with `:least` examples if it is worse at all.
  """
  def verdict(examples, old, now, price, opts \\ []) do
    opts = Cascode.Options.validate!(opts, least: 20, clear: 1.64)
    gains = for e <- examples, do: price.(e, old) - price.(e, now)
    enough? = length(examples) >= opts[:least]

    cond do
      Enum.sum(gains) < 0 and (enough? or clear?(Enum.map(gains, &(-&1)), opts[:clear])) -> :taken_back
      enough? -> :kept
      true -> :on_trial
    end
  end

  @doc "The bars between the numbers that were seen, and the lowest of them."
  def between([]), do: []

  def between(seen) do
    seen = seen |> Enum.uniq() |> Enum.sort()
    [hd(seen) | seen |> Enum.chunk_every(2, 1, :discard) |> Enum.map(fn [a, b] -> (a + b) / 2 end)]
  end

  defp clear?(gains, clear) do
    sum = Enum.sum(gains)
    sum > 0 and sum >= clear * :math.sqrt(Enum.sum(Enum.map(gains, &(&1 * &1))))
  end
end
