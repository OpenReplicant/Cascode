defmodule Cascode.Now.Activation do
  @moduledoc """
  The arithmetic of the picture of now (`Cascode.Now`), without a process, a clock or a graph: how strongly a thing is lit,
  what it passes on to what it is linked to, and how it fades.

  A picture is a map of things by id; each has an `:activation` above 0 and at most 1. Two lightings of one thing add up as
  chances do, `1 - (1 - a)(1 - b)`: each brings it nearer to 1, and none brings it past.

  The numbers, all options of `Cascode.Now`. None was fitted to data; the reasons are what to argue with:

  - `:event` (0.8), what a thing named by an event gets. Below 1, so that a thing named again stands above one named once;
  - `:answer` (0.3), what one named by the assistant's own answer gets. A thing that every answer names, and nobody else,
    comes to rest near 0.5, so it stays below whatever was just named from outside;
  - `:change` (0.2), what one gets when it changed in the graph: less than an answer, since nobody here spoke of it;
  - `:few` (5): one lighting of more things than this is divided among them, so a pasted log or a bulk load does not fill the
    picture;
  - `:keep` (0.6), what is left after one more event. With `:floor` a thing named once is gone after eight events, about as long
    as a message is sent along with later ones (6 to 11);
  - `:half_life` (30 minutes), for time alone: a short break leaves the picture as it was, half a day clears it;
  - `:floor` (0.02): what is below it is dropped. It is also what keeps a thing with very many links from lighting them all;
  - `:most` (100), the most things in a picture; the weakest go first.
  """

  @defaults [
    event: 0.8,
    answer: 0.3,
    change: 0.2,
    few: 5,
    keep: 0.6,
    half_life: :timer.minutes(30),
    floor: 0.02,
    most: 100
  ]

  @type thing :: %{
          required(:id) => String.t(),
          required(:name) => String.t(),
          required(:type) => String.t(),
          optional(atom) => term
        }
  @type picture :: %{String.t() => map}

  @doc "The names of the numbers."
  def names, do: Keyword.keys(@defaults)

  @doc "The numbers, with the defaults for what `opts` leaves out; raises for one that cannot be right."
  def numbers!(opts \\ []) do
    set = @defaults |> Keyword.merge(opts) |> Map.new()

    for k <- [:event, :answer, :change, :keep, :floor],
        not (is_number(set[k]) and set[k] > 0 and set[k] <= 1),
        do: raise(ArgumentError, "#{inspect(k)} is a number above 0 and at most 1")

    for k <- [:few, :half_life, :most],
        not (is_integer(set[k]) and set[k] > 0),
        do: raise(ArgumentError, "#{inspect(k)} is a whole number above 0")

    set
  end

  @doc "How much each of `things` gets from one lighting of `strength`: all of it when they are few, else a part."
  @spec divided([thing], number, map) :: [{thing, float}]
  def divided(things, strength, set) do
    each = strength * min(1, set.few / max(length(things), 1))
    for t <- things, do: {t, each}
  end

  @doc """
  What a thing lit by `strength` passes on over its `links`, each `{thing, spread}`: the strength times the link's spread,
  shared among all it is linked to. A thing linked more than once counts once, by the link that passes on most.
  """
  @spec passed_on([{thing, number}], number) :: [{thing, float}]
  def passed_on(links, strength) do
    best = Enum.reduce(links, %{}, fn {t, s}, acc -> Map.update(acc, t.id, {t, s}, fn {t, b} -> {t, max(b, s)} end) end)
    for {_, {t, spread}} <- best, do: {t, strength * spread / map_size(best)}
  end

  @doc "The picture with each `{thing, strength}` lit, the weakest dropped."
  @spec light(picture, [{thing, number}], map) :: picture
  def light(picture, lit, set) do
    lit
    |> Enum.reduce(picture, fn {thing, strength}, acc ->
      before = Map.get(acc, thing.id, %{activation: 0.0})
      a = 1 - (1 - before.activation) * (1 - strength)
      Map.put(acc, thing.id, before |> Map.merge(thing) |> Map.put(:activation, min(a, 1.0)))
    end)
    |> trim(set)
  end

  @doc "The picture after one more event."
  def fade(picture, :event, set), do: scale(picture, set.keep, set)
  # and after `ms` of time
  def fade(picture, ms, set) when is_integer(ms) and ms >= 0,
    do: scale(picture, :math.pow(0.5, ms / set.half_life), set)

  @doc "The things of a picture, the most active first."
  @spec sorted(picture) :: [map]
  def sorted(picture), do: picture |> Map.values() |> Enum.sort_by(&{-&1.activation, &1.name, &1.id})

  defp scale(picture, by, set),
    do: picture |> Map.new(fn {id, t} -> {id, %{t | activation: t.activation * by}} end) |> trim(set)

  defp trim(picture, set) do
    kept = Map.filter(picture, fn {_, t} -> t.activation >= set.floor end)
    if map_size(kept) <= set.most, do: kept, else: kept |> sorted() |> Enum.take(set.most) |> Map.new(&{&1.id, &1})
  end
end
