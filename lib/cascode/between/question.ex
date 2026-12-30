defmodule Cascode.Between.Question do
  @moduledoc """
  A question that an agent asks itself, as data, and how it is answered (`Cascode.Between` says when).

      {"name": "promised", "on": "turn", "after_seconds": 3,
       "when": {"field": "reply", "matches": "(?i)let me (check|look)"},
       "ask": [{"as": "said", "ask": "Which things did I say I would do just now?", "start": "I said"},
               {"as": "left", "ask": "Which of those did I do, and which not?", "start": "I"}],
       "then": {"choose": ["look up", "tell them"]}}

    * `on`: what raises it. `turn` (the default), an exchange that meets `when` (`Cascode.Condition`, over `asked`, `reply` and what the program adds); `silence`, a long
      one; `leaving`, exchanges that are about to be dropped; `call`, only `Cascode.Between.ask/3`;
    * `after_seconds` (3): how long it has to be quiet before it is asked;
    * `ask`: one thing after the other. Each has a name for its answer (`as`) and its words (`ask`), in which `{NAME}` is an earlier answer or something given, `{asked}` for one. Further:
      `start`, how the answer begins; `most`, its tokens; `ends`, what ends it beside a new line; `one_of`, it is one of these words and nothing else; `blank`, instructions (a list
      of lines) for a question that needs nothing of the talk: it is asked by itself, in the slot for small ones;
    * `then`: what may come of it. `{"choose": [...]}` lets the model choose one of these things to do, or nothing, and say what about. `{"note": NAME, "when": {NAME: [...]}}` makes a
      note of that answer when the others are so. `{"carry": NAME}`, or a list of them, takes the answer along when the talk is made shorter.

  An answer is plain text up to the end of the line. JSON is only written where the program reads it, for `choose`.

  **How to word one.** From a trial with a model of 26 billion parameters (docs/between.md): a question from outside is mostly answered with "none"; asked as the start of the model's own
  thought, with a few first words of the answer, it finds something. One that calls something back goes before one that judges it. Do not say that "nothing" is a fine answer.
  """
  alias Cascode.{Condition, JSON, Slot, Talk}

  @aside "(It is quiet, and this is your own time. Nobody hears it: you think for yourself, in plain words, and only of what was really said.)"
  @on ~w(turn silence leaving call)
  @word ~S<([^"\\\x00-\x1F] | "\\\"")>

  @type t :: map

  @doc "The questions by name, from a list or a JSON file. Raises `ArgumentError` where one is not well formed."
  @spec load!([map] | String.t()) :: %{String.t() => t}
  def load!(path) when is_binary(path), do: path |> File.read!() |> JSON.decode!() |> load!()

  def load!(list) when is_list(list) do
    names = Enum.map(list, & &1["name"])
    names == Enum.uniq(names) || raise ArgumentError, "two questions have one name"
    Map.new(list, &{&1["name"], check!(&1)})
  end

  @doc "Raises `ArgumentError` unless `q` is well formed; gives it with what it left out."
  @spec check!(map) :: t
  def check!(%{"name" => name, "ask" => [_ | _] = ask} = q) when is_binary(name) do
    q = Map.merge(%{"on" => "turn", "after_seconds" => 3, "then" => %{}}, q)
    bad = &raise(ArgumentError, "question #{name}: #{&1}")

    extra = Map.keys(q) -- ~w(name on when after_seconds ask then)
    extra == [] || bad.("it has no #{Enum.join(extra, ", ")}")
    q["on"] in @on || bad.("on is one of #{Enum.join(@on, ", ")}")
    (is_number(q["after_seconds"]) and q["after_seconds"] >= 0) || bad.("after_seconds is a number")
    if q["when"], do: Condition.check!(q["when"])

    for one <- ask do
      (is_binary(one["as"]) and is_binary(one["ask"])) || bad.("each thing it asks has \"as\" and \"ask\"")
      extra = Map.keys(one) -- ~w(as ask start most ends one_of blank)
      extra == [] || bad.("#{one["as"]} has no #{Enum.join(extra, ", ")}")
    end

    names = Enum.map(ask, & &1["as"])
    then = q["then"]
    Map.keys(then) -- ~w(choose note when carry) == [] || bad.("then has choose, note with when, or carry")

    for name <- [then["note"] | List.wrap(then["carry"])] ++ Map.keys(then["when"] || %{}),
        name != nil and name not in names do
      bad.("nothing in it is called #{name}")
    end

    q
  end

  def check!(q), do: raise(ArgumentError, "a question has a name and what to ask: #{inspect(q)}")

  @doc "Whether an exchange raises it. `data` has `asked` and `reply`."
  def raised?(%{"on" => "turn"} = q, data), do: q["when"] == nil or Condition.matches?(data, q["when"])
  def raised?(_, _), do: false

  @doc """
  Answers it: `{:ok, %{"question" => name, "card" => %{as => answer}}}`, with `"do"` and `"about"` where something was chosen. `slots` are those of the talk and of small questions, `given` what
  its words may name. `:told` is called with each answer as it comes, `%{"as", "ask", "answer"}`, and with the
  bare words that the model wrote; those of a thought that was ended, by name, are `:done` the next time and not asked again. `:most` is for those that do not say. Everything is written after the talk and nothing of it is kept: the next prompt is again the talk, and what
  was written here is dropped from the slot.
  """
  @spec think({Slot.t(), Slot.t()}, Talk.t(), t, map, keyword) :: {:ok, map} | {:error, term}
  def think({slot, small}, talk, q, given \\ %{}, opts \\ []) do
    {told, done, most} = {opts[:told] || fn _, _ -> :ok end, opts[:done] || %{}, opts[:most] || 120}

    got =
      Enum.reduce_while(q["ask"], {Talk.prompt(talk, @aside), %{}}, fn one, {text, card} ->
        ask = fill(one["ask"], Map.merge(given, card))
        # a start that ends in a blank would be read as another word than the one that is meant
        start = String.trim_trailing(one["start"] || "")
        prompt = if one["blank"], do: blank(small.how, one["blank"], ask) <> start, else: text <> ask <> "\n" <> start
        had = done[one["as"]]

        case if(had, do: {:ok, had}, else: write(if(one["blank"], do: small, else: slot), prompt, how(one, most))) do
          {:ok, said} ->
            said = String.trim_trailing(said)
            if had == nil, do: told.(%{"as" => one["as"], "ask" => ask, "answer" => String.trim(start <> said)}, said)
            text = if one["blank"], do: text, else: prompt <> said <> "\n\n"
            {:cont, {text, Map.put(card, one["as"], String.trim(said))}}

          wrong ->
            {:halt, wrong}
        end
      end)

    with {text, %{} = card} <- got do
      made = %{"question" => q["name"], "card" => card}
      if may = q["then"]["choose"], do: choose(slot, text, made, may), else: {:ok, made}
    end
  end

  defp fill(words, given) do
    Regex.replace(~r/\{(\w+)\}/, words, fn all, name -> if(v = given[name], do: Slot.plain(to_string(v)), else: all) end)
  end

  defp blank(%{"system" => [a, b], "user" => [c, d], "reply" => [e, _]}, lines, ask),
    do: a <> (lines |> List.wrap() |> Enum.join("\n")) <> b <> c <> ask <> d <> e

  defp how(%{"one_of" => some}, _),
    do: [n_predict: 16, temperature: 0.0, grammar: "root ::= " <> Enum.map_join(some, " | ", &JSON.encode!/1)]

  defp how(one, most),
    do: [n_predict: one["most"] || most, temperature: 0.3, stop: ["\n" | List.wrap(one["ends"])]]

  defp choose(slot, text, made, may) do
    each = Enum.map_join(may, " | ", &~s("#{&1}: " #{@word}{3,160}))
    grammar = ~s<root ::= (#{each} | "nothing") "\\"}">

    with {:ok, said} <- write(slot, text <> ~S({"do": "), n_predict: 80, grammar: grammar, temperature: 0.2) do
      case said |> String.replace_suffix(~S("}), "") |> String.split(": ", parts: 2) do
        [what, about] -> {:ok, Map.merge(made, %{"do" => what, "about" => String.trim(about)})}
        _ -> {:ok, made}
      end
    end
  end

  defp write(slot, prompt, opts),
    do: with({:ok, said, _} <- Slot.stream(slot, prompt, opts, "", &(&2 <> &1)), do: {:ok, said})

  @doc "The lines of the answers that go along when the talk is made shorter, each with how it began."
  def carried(%{"then" => then, "ask" => ask}, card) do
    for %{"as" => as} = one <- ask,
        as in List.wrap(then["carry"]),
        (card[as] || "") =~ ~r/\p{L}/u,
        do: String.trim("#{one["start"]} #{card[as]}")
  end

  @doc "How much of what `line` names was said in the talk, 0 to 1. A model takes things out of its own instructions for things that were said."
  def said(line, talk), do: share(line, Enum.map_join(talk.turns, " ", fn {q, r} -> q <> " " <> r end))

  @doc "How alike two lines are, 0 to 1, by their longer words."
  def alike(a, b), do: max(share(a, b), share(b, a))

  @doc """
  The note that comes of the answers, or nil. `said` is all that the person said in this talk, `known` what is noted already: a note that names a name or a figure from neither is made up, and
  one that says about the same as an older one is none (`same`, 0.7).
  """
  def note(%{"card" => card}, q, said, known, same \\ 0.7) do
    with %{"note" => name} = then <- q["then"],
         true <- Enum.all?(then["when"] || %{}, fn {k, some} -> card[k] in some end),
         line when line != "" <- String.trim_trailing(card[name], "."),
         line = String.upcase(String.slice(line, 0, 1)) <> String.slice(line, 1..-1//1) <> ".",
         [] <- made_up(line, [said | known]),
         false <- Enum.any?(known, &(share(line, &1) >= same)) do
      line
    else
      _ -> nil
    end
  end

  # names and figures; the first word is written large anyway
  defp made_up(line, from) do
    from = from |> Enum.flat_map(&words/1) |> MapSet.new()

    [first | rest] = String.split(line)

    ~r/\p{Lu}\p{L}+|\d[\d.,:]*\d|\d/u
    |> Regex.scan(Enum.join([String.downcase(first) | rest], " "))
    |> List.flatten()
    |> Enum.reject(fn w -> Enum.all?(words(w), &(&1 in from)) end)
  end

  # how much of what `a` says stands in `b`
  defp share(a, b) do
    b = b |> words() |> MapSet.new(&stem/1)

    case for(w <- words(a), String.length(w) > 3, do: stem(w)) do
      [] -> 0.0
      some -> Enum.count(some, &(&1 in b)) / length(some)
    end
  end

  defp stem(word), do: String.slice(word, 0, 5)
  defp words(text), do: ~r/[\p{L}\p{N}]+/u |> Regex.scan(String.downcase(text)) |> List.flatten()
end
