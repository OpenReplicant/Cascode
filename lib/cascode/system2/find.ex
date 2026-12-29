defmodule Cascode.System2.Find do
  @moduledoc """
  Search in files by words, for the `read` tool: the places that hold most of them, the best first, each with the lines next
  to it. So one call with a few words does what a model else does with a call for each word.

  A word counts where a word begins (`port` is in `DESKTOP_PORT` and `ports`, not in `report`), and the rarer it is in these
  files, the more it is worth. A line that is very long, such as a row of a table, is taken in parts, each shown after the
  start of its line. Nothing is kept between two searches: the files are read each time.
  """

  @options [named: 5, places: 14, each: 4, usual: 160, part: 600, beside: 240, start: 70]

  @doc """
  Searches `files`, each `{file, the path to show}`, for the words of `text`; the answer is at most `max` characters.
  `nil` when nothing holds one, `:none` when `text` has no word.

  Options: `:places` (14), the most that are shown, and `:each` (4), as many from one file before the others have had theirs;
  `:named` (5), the most files shown for their name; `:part` (600), the characters of a line that are shown, a longer one being taken in
  parts of as many, each after the line's first `:start` (70); `:beside` (240), how long a line next to a place may be to be shown;
  `:usual` (160), the bytes of a part that counts as it is, a longer one less (BM25's correction for length).
  """
  def search(files, text, max, opts \\ []) do
    o = opts |> Cascode.Options.validate!(@options) |> Map.new()

    case words(text) do
      [] -> :none
      words -> search(files, words, text |> String.trim() |> String.downcase(), max, o)
    end
  end

  # a model writes several words, or a pattern such as a|b
  defp words(text) do
    text
    |> String.downcase()
    |> String.split(~r/[^\p{L}\p{N}_.\-\/]+/u)
    |> Enum.map(&trim/1)
    |> Enum.uniq()
    |> List.delete("")
  end

  defp trim(word), do: String.replace(word, ~r/^[.\-\/]+|[.\-\/]+$/u, "")

  defp search(files, words, text, max, o) do
    marks = for w <- words, do: {w, Regex.compile!("(?<!\\p{L})" <> Regex.escape(w), "iu")}
    any = Regex.compile!("(?<!\\p{L})(?:" <> Enum.map_join(words, "|", &Regex.escape/1) <> ")", "iu")

    held =
      files
      |> Task.async_stream(&parts(&1, marks, any, o), ordered: true, timeout: :infinity)
      |> Enum.flat_map(fn {:ok, held} -> List.wrap(held) end)

    total = Enum.sum(for {_, parts, _} <- held, do: tuple_size(parts))
    often = Enum.frequencies(for {_, _, hits} <- held, {_, has} <- hits, w <- has, do: w)
    worth = Map.new(often, fn {w, n} -> {w, :math.log(1 + total / n)} end)
    places = held |> Enum.flat_map(&places(&1, worth, text, o)) |> Enum.sort_by(&elem(&1, 0), :desc) |> few(o)
    named = named(files, marks, o)
    missing = words -- Map.keys(often)
    if places == [] and named == [], do: nil, else: show(named, missing, places, max, o)
  end

  # the files whose names hold half of the words or more
  defp named(files, marks, o) do
    for({_, path} <- files, n = length(held(Path.basename(path), marks)), n * 2 >= length(marks), do: {n, path})
    |> Enum.sort_by(&elem(&1, 0), :desc)
    |> Enum.take(o.named)
    |> Enum.map(&elem(&1, 1))
  end

  defp held(text, marks), do: for({w, mark} <- marks, Regex.match?(mark, text), do: w)

  # a file's parts, {line number, start of its line, text}, and which words each holds; nil when none does or it is no text
  defp parts({file, path}, marks, any, o) do
    with {:ok, all} <- File.read(file), true <- String.valid?(all), true <- Regex.match?(any, all) do
      parts = for {line, n} <- all |> String.split("\n") |> Enum.with_index(1), part <- cut(line, n, o), do: part
      hits = for {{_, _, text}, i} <- Enum.with_index(parts), Regex.match?(any, text), do: {i, held(text, marks)}
      {path, List.to_tuple(parts), Map.new(hits)}
    else
      _ -> nil
    end
  end

  defp cut(line, n, %{part: part}) when byte_size(line) <= part, do: [{n, "", line}]

  defp cut(line, n, %{part: part} = o) do
    [first | rest] = Regex.scan(~r/.{1,#{part}}(?:\s|$)|.{1,#{part}}/u, line) |> List.flatten()
    start = String.slice(line, 0, o.start) <> " [...] "
    [{n, "", first} | for(part <- rest, do: {n, start, part})]
  end

  # what stands next to it counts half, and the text as it was asked counts as much as all its words again
  defp places({path, parts, hits}, worth, text, o) do
    # in the file's order, which equal ones keep
    for {i, has} <- Enum.sort(hits) do
      sum = fn words -> Enum.sum(for w <- words, do: worth[w]) end
      beside = Enum.uniq(Map.get(hits, i - 1, []) ++ Map.get(hits, i + 1, [])) -- has

      whole =
        if length(has) > 1 and String.contains?(String.downcase(elem(elem(parts, i), 2)), text), do: sum.(has), else: 0

      size = parts |> elem(i) |> elem(2) |> byte_size()
      {(sum.(has) + sum.(beside) / 2 + whole) / (0.6 + 0.4 * max(size / o.usual, 1)), path, i, parts}
    end
  end

  defp few(places, o) do
    places
    |> Enum.map_reduce(%{}, fn {_, path, _, _} = place, seen ->
      {{place, seen[path] || 0}, Map.update(seen, path, 1, &(&1 + 1))}
    end)
    |> elem(0)
    |> Enum.split_with(fn {_, before} -> before < o.each end)
    |> then(fn {first, rest} -> Enum.map(first ++ rest, &elem(&1, 0)) end)
  end

  defp show(named, missing, places, max, o) do
    head = if missing != [] and places != [], do: ["[nothing holds: #{Enum.join(missing, ", ")}]"], else: []
    head = head ++ for path <- named, do: "#{path} (by its name)"
    room = max - 200 - String.length(Enum.join(head, "\n"))

    {shown, _, _, left} =
      Enum.reduce_while(places, {Enum.reverse(head), MapSet.new(), room, length(places)}, fn place,
                                                                                             {out, seen, room, left} ->
        {lines, seen} = lines(place, seen, o)
        text = Enum.join(lines, "\n")
        room = room - String.length(text) - 1

        cond do
          lines == [] -> {:cont, {out, seen, room, left - 1}}
          room < 0 or length(places) - left >= o.places -> {:halt, {out, seen, room, left}}
          true -> {:cont, {[text | out], seen, room, left - 1}}
        end
      end)

    more =
      if left > 0, do: ["[#{left} more lines hold some of it; add a word, or look in one folder or file]"], else: []

    Enum.join(Enum.reverse(more ++ shown), "\n")
  end

  # a place as grep shows it, `path:line: text`, and the short lines next to it with a dash; nothing is shown twice
  defp lines({_, path, i, parts}, seen, o) do
    if {path, i} in seen do
      {[], seen}
    else
      near =
        for j <- (i - 1)..(i + 1),
            j in 0..(tuple_size(parts) - 1)//1 and {path, j} not in seen,
            {n, start, text} = elem(parts, j),
            j == i or (start == "" and byte_size(text) <= o.beside and String.trim(text) != ""),
            do: {j, if(j == i, do: "#{path}:#{n}: #{start}#{text}", else: "#{path}-#{n}- #{text}")}

      {Enum.map(near, &elem(&1, 1)), Enum.reduce(near, seen, fn {j, _}, seen -> MapSet.put(seen, {path, j}) end)}
    end
  end
end
