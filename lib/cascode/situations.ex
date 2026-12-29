defmodule Cascode.Situations do
  @moduledoc """
  What kind of situation this is: several at once, each with how likely it is, coming and going by themselves. An environment is where an agent is and what
  it can sense and do; a situation is how it reads that.

      {Cascode.Questions, name: :asks, questions: questions, ask: ask, then: {Cascode.Situations, Cascode.Situations.new(%{
        "work"    => %{"about" => "they are working", "manner" => "Short and to the point.", "set" => %{"interrupt" => 0.2}},
        "play"    => %{"about" => "they have time off", "manner" => "Relaxed; joke.", "set" => %{"interrupt" => 0.8}, "apart" => ["work"]},
        "company" => %{"about" => "somebody else can hear", "deny" => ["private"]}})}}

  **What speaks for one** is a question's answer (`Cascode.Questions`) whose name is `says.` and then who says it: `"says.calendar" => %{"work" => 0.9, "play" => 0.2}`. A
  probability of 0.5 says nothing. What says it may be a rule, a small model or a large one. It counts as long as it stands, and once it was taken back (`nil`, or a rule
  that no longer holds) it fades by half in `half_life_ms` (10 minutes), so a situation lingers a little. `prior` (0.2) is how likely it is when nothing speaks.

  **What it tells** are the features `situation.NAME`, in tenths, which can wake questions, and `situation.clash` with two that are `apart` and both more likely
  than not: that is worth a question, or a word with the person.

  **What it changes**: `allowed?/2`, `setting/3` and `line/1`. A situation can only forbid, and does so from `careful` (0.2) on: a guess makes an agent more careful, never less.

  **It learns** from `correct/2`. How much each source counts for each situation starts at 1 and moves with every correction, by the error that was made. Nothing of
  the agent's own doing should be given as a source, or it would believe itself.
  """
  alias Cascode.{Options, Questions}

  @keys ~w(about manner set deny apart prior)

  @doc "The situations by name. Options: `:half_life_ms`, `:careful`, `:rate` (0.3, how fast it learns) and `:learned` (`learned/1` of an earlier one)."
  def new(situations, opts \\ []) do
    opts = Options.validate!(opts, half_life_ms: 600_000, careful: 0.2, rate: 0.3, learned: %{})

    for {name, about} <- situations do
      why = &raise(ArgumentError, "the situation #{inspect(name)} #{&1}")

      (is_binary(name) and name =~ ~r/\A[a-z][a-z0-9_]{0,29}\z/ and name != "clash") ||
        why.("has a name of small letters, digits and `_`")

      (is_map(about) and Map.keys(about) -- @keys == []) || why.("has only #{Enum.join(@keys, ", ")}")
      Enum.all?(about["apart"] || [], &is_map_key(situations, &1)) || why.("is `apart` from one that is not there")
    end

    Map.merge(Map.new(opts), %{of: situations, said: %{}})
  end

  @doc false
  # the `:then` of Cascode.Questions
  def hear(s, some, none, at) do
    said =
      for {"says." <> who, %{} = p} <- some, into: s.said do
        {who, %{p: for({k, v} <- p, is_map_key(s.of, k), is_number(v), into: %{}, do: {k, v}), gone: nil}}
      end

    said = for "says." <> who <- none, is_map_key(said, who), reduce: said, do: (said -> put_in(said[who].gone, at))
    s = %{s | said: said}
    {told(s, at), s}
  end

  defp told(s, at) do
    p = likely(s, at)

    clash =
      for {a, about} <- s.of, b <- about["apart"] || [], p[a] > 0.5, p[b] > 0.5, do: Enum.join(Enum.sort([a, b]), "+")

    clash = clash |> Enum.uniq() |> Enum.sort() |> List.first()
    Map.new(p, fn {k, v} -> {"situation." <> k, Float.round(v, 1)} end) |> Map.put("situation.clash", clash)
  end

  @doc "How likely each is at a time (`System.monotonic_time(:millisecond)`), from the state."
  def likely(s, at \\ now()) do
    Map.new(s.of, fn {name, about} ->
      {name,
       sigmoid(
         logit(about["prior"] || 0.2) + bias(s, name) +
           Enum.sum(for {who, x} <- signs(s, name, at), do: weight(s, who, name) * x)
       )}
    end)
  end

  defp signs(s, name, at) do
    for {who, %{p: %{^name => p}, gone: gone}} <- s.said,
        do: {who, logit(p) * if(gone, do: :math.pow(0.5, (at - gone) / s.half_life_ms), else: 1.0)}
  end

  defp weight(s, who, name), do: s.learned[who <> ">" <> name] || 1.0
  defp bias(s, name), do: s.learned[">" <> name] || 0.0

  @doc "How likely each situation is now, of a running `Cascode.Questions`. Looking also tells what faded meanwhile."
  def now_likely(pid), do: Questions.state(pid, fn s -> {likely(s), told(s, now()), s} end)

  @doc """
  Says what was so: `%{"work" => true, "play" => false}`. Every source that spoke counts for more or less from now on, and what was said holds now, until it
  fades like the rest.
  """
  def correct(pid, %{} = right) do
    Questions.state(pid, fn s ->
      s = learn(s, right, now())
      word = Map.new(right, fn {name, so} -> {name, if(so, do: 0.98, else: 0.02)} end)
      s = put_in(s.said["person"], %{p: word, gone: now()})
      {:ok, told(s, now()), s}
    end)
  end

  @doc "The state after a correction, without the word of the person in it: what `correct/2` learns."
  def learn(s, right, at) do
    p = likely(s, at)

    learned =
      for {name, so} <- right, is_map_key(s.of, name), reduce: s.learned do
        learned ->
          off = if(so, do: 1.0, else: 0.0) - p[name]

          for {who, x} <- signs(s, name, at),
              who != "person",
              reduce: Map.put(learned, ">" <> name, bias(s, name) + s.rate * off) do
            learned ->
              Map.put(learned, who <> ">" <> name, (weight(s, who, name) + s.rate * off * x) |> max(0.0) |> min(3.0))
          end
      end

    %{s | learned: learned}
  end

  @doc "What was learned, to be kept and given to `new/2` again."
  def learned(pid), do: Questions.state(pid, &{&1.learned, %{}, &1})

  @doc "Whether something is allowed: not when a situation that may well be so denies it."
  def allowed?(s, what) when is_map(s) do
    p = likely(s)
    not Enum.any?(s.of, fn {name, about} -> what in (about["deny"] || []) and p[name] >= s.careful end)
  end

  def allowed?(pid, what), do: Questions.state(pid, &{allowed?(&1, what), %{}, &1})

  @doc "A number that the situations set, each by how likely it is; `default` counts for what is left."
  def setting(s, key, default) when is_map(s) do
    p = likely(s)
    found = for {name, %{"set" => %{^key => v}}} <- s.of, do: {p[name], v}
    sum = Enum.sum(Enum.map(found, &elem(&1, 0)))
    rest = max(1.0 - sum, 0.0)
    (Enum.sum(Enum.map(found, fn {p, v} -> p * v end)) + rest * default) / (sum + rest)
  end

  def setting(pid, key, default), do: Questions.state(pid, &{setting(&1, key, default), %{}, &1})

  @doc "A short line for the end of a prompt: those that are more likely than not, the likeliest first, and the manner of the first that has one."
  def line(s) when is_map(s) do
    here = s |> likely() |> Enum.filter(fn {_, p} -> p > 0.5 end) |> Enum.sort_by(&{-elem(&1, 1), elem(&1, 0)})
    manner = Enum.find_value(here, "", fn {name, _} -> if m = s.of[name]["manner"], do: " " <> m end)

    if here == [],
      do: "",
      else:
        "Situation: " <>
          Enum.map_join(here, "; ", fn {n, p} ->
            "#{s.of[n]["about"] || n} (#{if p > 0.85, do: "clear", else: "likely"})"
          end) <> "." <> manner
  end

  def line(pid), do: Questions.state(pid, &{line(&1), %{}, &1})

  defp logit(p), do: with(p = p |> max(0.02) |> min(0.98), do: :math.log(p / (1 - p)))
  defp sigmoid(x), do: 1 / (1 + :math.exp(-x))
  defp now, do: System.monotonic_time(:millisecond)
end
