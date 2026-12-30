defmodule Cascode.Expect do
  @moduledoc """
  What follows from what, learned by counting: how likely each value of a thing is, from what is known before it. It is said before the thing is known, so every time shows how good it is, without
  anybody's word for it.

      e = Cascode.Expect.new([{"they", ["asked", "told", "corrected"]}, {"end", ["heard out", "cut off"]}])
      {e, came} = Cascode.Expect.came(e, %{"hour" => "night", "they" => "corrected", "end" => "cut off"})
      Cascode.Expect.odds(e, "end", %{"hour" => "night", "they" => "corrected"})
      #=> %{"cut off" => 0.7, "heard out" => 0.3}

  The things come in the order in which they get to be known, each with the few values it may have. What a record has beside them (`hour`) is given: it helps to foresee and is not foreseen. Each
  thing is foreseen from what is given, from those before it, and from all of the record before (`last they`).

  Many simple ideas are held at once: that nothing before it matters, that one thing does, that two do. Each counts how often what came after a state like this one, and leans on the wider idea where
  it has seen little. All have a say, each as much as it was right before (a Bayesian mixture under logarithmic loss), so a connection has to earn its place, and `telling/2` shows which did. It holds
  one idea for every pair of things known, so it is for some ten things and not for hundreds.

  Bits: 1 for what was as likely as not, 3.3 for one chance in ten. A value, with no process; to keep it, count the records again at the start.
  """
  @enforce_keys [:things]
  defstruct things: [],
            values: %{},
            last: nil,
            wider: 2.0,
            anew: 0.01,
            seen: %{},
            trust: %{},
            times: %{},
            bits: %{},
            usual: %{},
            square: %{}

  @doc """
  `things`: `[{name, values}]`, in order. `:wider` (2.0): how many times seen it takes for a narrow idea to count as much as the wider one. `:anew` (0.01): how much of the trust is dealt out anew each
  time, since the world changes.
  """
  def new(things, opts \\ []) do
    opts = Cascode.Options.validate!(opts, wider: 2.0, anew: 0.01)
    %__MODULE__{things: Enum.map(things, &elem(&1, 0)), values: Map.new(things), wider: opts[:wider], anew: opts[:anew]}
  end

  @doc "`%{value => how likely}` for a thing, from a state `%{name => value}`."
  def odds(e, thing, state) do
    ideas = ideas(state)
    trust = trust(e, thing, ideas)
    Map.new(e.values[thing], fn v -> {v, ideas |> Enum.map(&(trust[&1] * p(e, thing, &1, state, v))) |> Enum.sum()} end)
  end

  @doc """
  A whole record came: `{e, [%{thing, value, p, bits, usual}]}`. `p` is what it was given before it was known, `usual` the bits it would have been without a look at the state. A thing that is not in
  it, or has another value than those it may have, is left out.
  """
  def came(e, record) do
    known = Map.reject(record, fn {name, v} -> name in e.things and v not in e.values[name] end)
    given = Map.drop(known, e.things)

    {e, _, came} =
      for name <- e.things, v = known[name], reduce: {e, Map.merge(e.last || %{}, given), []} do
        {e, state, came} ->
          {e, one} = one(e, name, state, v)
          {e, Map.put(state, name, v), [one | came]}
      end

    {%{e | last: known |> Map.take(e.things) |> Map.new(fn {n, v} -> {"last " <> n, v} end)}, Enum.reverse(came)}
  end

  defp one(e, thing, state, value) do
    ideas = ideas(state)
    trust = trust(e, thing, ideas)
    each = Map.new(ideas, &{&1, p(e, thing, &1, state, value)})
    p = ideas |> Enum.map(&(trust[&1] * each[&1])) |> Enum.sum()
    {bits, usual} = {-:math.log2(p), -:math.log2(each[[]])}
    first = first(ideas)

    # an idea on something that is not there now keeps its trust
    now = Map.new(ideas, fn i -> {i, (1 - e.anew) * trust[i] * each[i] / p + e.anew * first[i]} end)
    add = fn m, x -> Map.update(m, thing, x, &(&1 + x)) end

    seen =
      Enum.reduce(ideas, e.seen, fn i, seen ->
        Map.update(seen, {thing, i, Enum.map(i, &state[&1])}, %{value => 1}, fn m ->
          Map.update(m, value, 1, &(&1 + 1))
        end)
      end)

    {%{
       e
       | seen: seen,
         trust: Map.put(e.trust, thing, Map.merge(e.trust[thing] || %{}, now)),
         times: add.(e.times, 1),
         bits: add.(e.bits, bits),
         usual: add.(e.usual, usual),
         square: add.(e.square, (usual - bits) * (usual - bits))
     }, %{thing: thing, value: value, p: p, bits: bits, usual: usual}}
  end

  @doc "Those of `came/2` that came against the odds, from so many bits on, the strangest first."
  def surprises(came, bits \\ 3.3), do: came |> Enum.filter(&(&1.bits >= bits)) |> Enum.sort_by(&(-&1.bits))

  @doc "How good it is at a thing, in bits a time: `%{times, bits, usual, gain, clear?}`, `clear?` when the gain is more than its own scatter. Nil for one that never came."
  def score(e, thing) do
    if n = e.times[thing] do
      gain = e.usual[thing] - e.bits[thing]

      %{
        times: n,
        bits: e.bits[thing] / n,
        usual: e.usual[thing] / n,
        gain: gain / n,
        clear?: gain > 1.64 * :math.sqrt(e.square[thing])
      }
    end
  end

  @doc "What foretells it, the most trusted first: `[{names, 0..1}]`."
  def telling(e, thing),
    do: (e.trust[thing] || %{}) |> Enum.reject(&(elem(&1, 0) == [])) |> Enum.sort_by(&(-elem(&1, 1)))

  defp ideas(state) do
    names = state |> Map.keys() |> Enum.sort()
    [[]] ++ Enum.map(names, &[&1]) ++ for(a <- names, b <- names, a < b, do: [a, b])
  end

  # before anything was seen: a third each for nothing, for one thing, for two
  defp first(ideas) do
    many = Enum.frequencies_by(ideas, &length/1)
    Map.new(ideas, &{&1, 1 / map_size(many) / many[length(&1)]})
  end

  defp trust(e, thing, ideas) do
    had = e.trust[thing] || %{}
    first = first(ideas)
    all = Map.new(ideas, &{&1, had[&1] || first[&1]})
    sum = all |> Map.values() |> Enum.sum()
    Map.new(all, fn {i, t} -> {i, t / sum} end)
  end

  defp p(e, thing, idea, state, value) do
    m = e.seen[{thing, idea, Enum.map(idea, &state[&1])}] || %{}

    {wider, w} =
      case idea do
        [] -> {1 / length(e.values[thing]), 1}
        [_] -> {p(e, thing, [], state, value), e.wider}
        [a, b] -> {(p(e, thing, [a], state, value) + p(e, thing, [b], state, value)) / 2, e.wider}
      end

    ((m[value] || 0) + w * wider) / (Enum.sum(Map.values(m)) + w)
  end
end
