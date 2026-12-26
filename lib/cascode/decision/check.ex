defmodule Cascode.Decision.Check do
  @moduledoc """
  A share of a decision's answers is judged again later, by something stronger, and an answer that no longer keeps what
  its cut promised is not said any more: the step is "not sure", as at a low score, and a later level takes it.

  Cuts (`Cascode.Decision.cuts/2`) hold for inputs like the ones they were fitted on, and inputs change. The implementation says
  that it is to be checked, and by what:

      %{"needs-lookup" => [run: ..., cuts: ..., by: "linear-3f2a",
                           check: [share: 0.1, target: 0.9, judge: [run: {MyLLM, :ask, []}, by: "qwen-27b", for: [:private, :open]]]]}

      Cascode.Decision.Check.run(loop)     # now and then: from a timer, or when nothing else is to be done

  - `:share` (required), from 0 to 1: how much of what it says is checked;
  - `:target` (0.9, as for the cuts): how often it must agree with the judge. A judge is wrong at times too, which counts
    against the implementation, so promise less than the cuts did where that matters;
  - `:judge`: an implementation of the same question (another model, a language model), with a `:by` other than the implementation's
    own, since nothing grades itself. It is given the question's input fields, not what was said. `:for` says which inputs
    it may see: `[:private, :open]` when it is on this machine, `[:open]` (the default) when it is not. An input is private
    unless it says `"private" => false`, whatever System 2's `:unmarked` is. The profile in force is not known here: under
    `local only`, give a judge on this machine. Without a judge, all wait for a person.

  **After the answer.** Deciding does nothing for a check but ask the ledger whether an answer is stopped. `run/2` reads
  the ledger, in the process that calls it, and may take as long as the judge does. With a session:

      :timer.apply_repeatedly(:timer.minutes(10), fn -> Check.run(Cascode.Session.loop(:assistant)) end)

  **Which are checked** follows from the number of the loop's decision in the ledger and the name of the skill's alone, by a hash (`chosen?/3`). Chosen by
  score, the checks would miss what they are for: on inputs it was not made for, a classifier is wrong with high scores
  too, and how often the doubtful answers are right says nothing about the rest. Any other choice made after seeing the
  answer bends the record in the same way, so `word/5` takes no word on an answer that was not chosen. The same ledger
  gives the same choice.

  **When it is stopped.** Each answer keeps a record of its own, as it has a cut of its own. A plain interval
  (`Cascode.Decision.wilson/2`) is right for one look at a record, not for a look after every check, and a long good record
  would hide a change. So this is a CUSUM (Page 1954): a tally that a disagreement raises and an agreement lowers, never
  below zero, by how much likelier each is at twice the disagreements that the target allows. At ln 1000 the output is
  stopped. A decision that just keeps the target is then stopped by chance once in 1000 checks at the most, on average,
  however often it is looked at; the better it is, the more rarely.

  **In the ledger** (none of it is shown to System 2, whatever its `:outcomes`):

  - `check`: `decision` (its number in the ledger), `name` (the skill's decision), `by`, `said`, `judge`, and `judged` with `agrees`; or a `reason`, when the judge gave no
    word. A judge is asked once; what it gave no word on waits for a person (`waiting/1`);
  - `stopped`: `name`, `by`, `said`, and what it rests on: `checked`, `agreed`, `target`;
  - `resumed`: `name`, `by`, `said`, and `source`, who set it right.

  A stop is for one implementation, by its `by`: another in its place starts with a clean record. The same one (new cuts under the
  same `by` are the same one) goes on when someone says so (`resume/4`), and its record begins again there. Nothing else ends a stop: a restart does not, nor does
  taking `:check` away. A stop only ever hands more to the later levels, so a judge that is too strict costs time, not wrong answers.
  """

  alias Cascode.{Ledger, Decision}
  alias Cascode.System2.Recipes
  alias Cascode.Tier.Skills
  require Logger

  @enforce_keys [:share]
  defstruct [:share, :judge, target: 0.9, for: [:open]]

  # the average number of checks between two stops by chance, at the least
  @between 1000

  @doc false
  # the implementation's `:check`, for its decision `op`; raises `ArgumentError` if it does not fit
  def new!(%Decision{name: name} = op, opts) do
    {judge, opts} = Keyword.pop(opts, :judge)
    {seen, judge} = Keyword.pop(judge || [], :for, [:open])
    check = struct!(__MODULE__, [for: seen] ++ opts)
    refuse = &raise(ArgumentError, "decision #{name}: #{&1}")

    is_binary(op.by) || refuse.("a check needs the implementation's :by, which its record is kept under")
    (is_number(check.share) and check.share > 0 and check.share <= 1) || refuse.(":share is above 0, up to 1")
    (is_number(check.target) and check.target > 0.5 and check.target < 1) || refuse.(":target is between 0.5 and 1")
    (match?([_ | _], seen) and seen -- [:private, :open] == []) || refuse.(":for is [:private], [:open] or both")

    if judge == [] do
      check
    else
      judge = Decision.new!(name, %{"input" => op.input, "allowedAnswers" => op.answers}, judge)
      (is_binary(judge.by) and judge.by != op.by) || refuse.("its judge needs a :by of its own")
      %{check | judge: judge}
    end
  end

  @doc "Whether what the decision `name` said in the ledger's entry `seq` is checked, at this share."
  @spec chosen?(String.t(), pos_integer, number) :: boolean
  def chosen?(name, seq, share) do
    <<n::32, _::binary>> = :crypto.hash(:sha256, "#{name} #{seq}")
    n < share * 0x100000000
  end

  @doc """
  Has the judges look at what was chosen and not yet judged, oldest first, `:most` (20) at a time, and stops what no longer
  keeps its target. Returns how many were `judged`; how many got no word (`no_word`); how many a judge may not see, being
  private or not (`withheld`), which wait for a person; and the entries `stopped`.
  """
  @spec run(Cascode.t(), keyword) :: %{
          judged: non_neg_integer,
          no_word: non_neg_integer,
          withheld: non_neg_integer,
          stopped: [map]
        }
  def run(loop, opts \\ []) do
    state = read(loop)

    {may, withheld} =
      for({_, %{asked: false} = a} <- Enum.sort(state.waiting), a.on.check.judge, do: a)
      |> Enum.split_with(&(if(&1.private, do: :private, else: :open) in &1.on.check.for))

    judged = may |> Enum.take(Keyword.get(opts, :most, 20)) |> Enum.map(&judge(&1, loop.ledger))
    no_word = Enum.count(judged, &(not is_map_key(&1, "judged")))
    # why is in the ledger; a crash's reason can hold what a person wrote
    if no_word > 0, do: Logger.warning("#{no_word} of #{length(judged)} checks got no word from their judge")

    # read again: others may have had their word meanwhile
    stopped =
      for {key, record} <- read(loop).records, over?(record), do: stop(key, record, state.decisions, loop.ledger)

    %{judged: length(judged) - no_word, no_word: no_word, withheld: length(withheld), stopped: stopped}
  end

  @doc """
  The chosen answers that nobody has judged yet, for a person, oldest first: `decision` (its number), `name`, `input` (its
  fields), `allowedAnswers` and `private`. What the decision said is left out, so that it leads nobody.
  """
  @spec waiting(Cascode.t()) :: [map]
  def waiting(loop) do
    for {{seq, name}, a} <- Enum.sort(read(loop).waiting) do
      about = %{"decision" => seq, "name" => name, "allowedAnswers" => a.on.answers, "private" => a.private}
      Map.put(about, "input", Map.new(a.on.input, &{&1, Cascode.Condition.lookup(a.input, &1)}))
    end
  end

  @doc "The word of `source` (a person) on an answer that waits: what should have been said. The next `run/2` counts it."
  @spec word(Cascode.t(), pos_integer, String.t(), String.t(), String.t()) :: :ok | {:error, String.t()}
  def word(loop, seq, name, judged, source) when is_binary(source) do
    answer = read(loop).waiting[{seq, name}]

    cond do
      answer == nil -> {:error, "no answer of #{name} in decision #{seq} waits for a word"}
      judged not in answer.on.answers -> {:error, "#{name} says one of #{inspect(answer.on.answers)}"}
      true -> with %{} <- record(answer, source, %{"judged" => judged}, loop.ledger), do: :ok
    end
  end

  @doc "Lets the decision `name` say `said` again, by the word of `source`. Its record begins again."
  @spec resume(Cascode.t(), String.t(), String.t(), String.t()) :: :ok | {:error, :not_stopped}
  def resume(loop, name, said, source) when is_binary(source) do
    by = with %Decision{by: by} <- decisions(loop)[name], do: by

    if Ledger.stopped?(loop.ledger, {name, by, said}) do
      entry = %{"kind" => "resumed", "name" => name, "by" => by, "said" => said, "source" => source}
      {:ok, _, _} = Ledger.append(loop.ledger, entry)
      :ok
    else
      {:error, :not_stopped}
    end
  end

  @doc "The record of an output after one more check (`nil`: the first): `checked`, `agreed` and the `tally`."
  @spec add(map | nil, boolean, number) :: map
  def add(nil, agrees?, target), do: add(%{checked: 0, agreed: 0, tally: 0.0}, agrees?, target)

  def add(record, agrees?, target) do
    # it says "stopped" from there on, so that what comes in with the same run does not undo it
    if over?(record) do
      record
    else
      by = if agrees?, do: :math.log((2 * target - 1) / target), else: :math.log(2)
      agreed = record.agreed + if(agrees?, do: 1, else: 0)
      %{checked: record.checked + 1, agreed: agreed, tally: max(record.tally + by, 0.0)}
    end
  end

  @doc "Whether a record no longer supports its target."
  @spec over?(map) :: boolean
  def over?(%{tally: tally}), do: tally >= :math.log(@between)

  ## The ledger

  defp decisions(%{tiers: tiers}), do: for({Skills, state} <- tiers, op <- Skills.decisions(state), into: %{}, do: op)

  # what waits for a word, `%{{seq, name} => answer}`, and the record of each output, by `{name, by, said}`
  defp read(loop) do
    checked = for {name, %{check: %{}} = op} <- decisions(loop), into: %{}, do: {name, op}
    state = %{decisions: checked, waiting: %{}, records: %{}}
    loop.ledger.path |> Ledger.read() |> Enum.reduce(state, &line(&1["entry"], &1["seq"], &2))
  end

  defp line(%{"kind" => "decision", "tried" => tried, "input" => input} = d, seq, s) do
    waiting =
      for %{"asked" => asked} <- tried,
          %{"name" => name, "said" => said, "by" => by} when said != nil <- asked,
          %{by: ^by} = op <- [s.decisions[name]],
          chosen?(name, seq, op.check.share),
          into: s.waiting do
        private = Recipes.private?(input, :private) or d["by"]["private"] == true
        {{seq, name}, %{seq: seq, on: op, said: said, input: input, private: private, asked: false}}
      end

    %{s | waiting: waiting}
  end

  # one word for each answer: a second, from two runs at once, finds nothing that waits
  defp line(%{"kind" => "check", "decision" => seq, "name" => name} = e, _, s) do
    case {s.waiting[{seq, name}], e} do
      {nil, _} ->
        s

      {a, %{"judged" => judged}} ->
        add = &add(&1, judged == a.said, a.on.check.target)
        records = Map.update(s.records, key(a), add.(nil), add)
        %{s | waiting: Map.delete(s.waiting, {seq, name}), records: records}

      _ ->
        put_in(s.waiting[{seq, name}].asked, true)
    end
  end

  # the record begins again, and what was said before is past
  defp line(%{"kind" => kind, "name" => name, "by" => by, "said" => said}, _, s) when kind in ~w(stopped resumed) do
    key = {name, by, said}
    waiting = Map.reject(s.waiting, fn {_, a} -> key(a) == key end)
    %{s | waiting: waiting, records: Map.delete(s.records, key)}
  end

  defp line(_, _, s), do: s

  defp key(%{on: op, said: said}), do: {op.name, op.by, said}

  defp judge(%{on: %{check: %{judge: judge}}} = answer, ledger) do
    {judged, asked} = Decision.ask(judge, answer.input)
    word = if judged, do: %{"judged" => judged}, else: %{"reason" => asked["reason"] || "not sure"}
    record(answer, judge.by, word, ledger)
  end

  defp record(answer, judge, word, ledger) do
    {name, by, said} = key(answer)
    word = with %{"judged" => judged} <- word, do: Map.put(word, "agrees", judged == said)
    about = %{"decision" => answer.seq, "name" => name, "by" => by, "said" => said, "judge" => judge}
    entry = about |> Map.merge(word) |> Map.put("kind", "check")
    {:ok, _, _} = Ledger.append(ledger, entry)
    entry
  end

  defp stop({name, by, said}, record, decisions, ledger) do
    entry = %{
      "kind" => "stopped",
      "name" => name,
      "by" => by,
      "said" => said,
      "checked" => record.checked,
      "agreed" => record.agreed,
      "target" => decisions[name].check.target
    }

    {:ok, _, _} = Ledger.append(ledger, entry)

    Logger.warning(
      "decision #{name} (#{by}) no longer says #{inspect(said)}: its judge agreed with #{record.agreed} of #{record.checked}"
    )

    entry
  end
end
