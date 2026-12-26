defmodule Cascode.System2.Keep do
  @moduledoc """
  What a loop was asked and what System 2 answered, given to a memory once the loop has been idle for a moment: soon enough for
  another agent to know of it, and not between two messages that follow each other. A memory that is slow to take something in wants a longer `:idle`. Which memory is a function: `Cascode.System2.Graphboard.keep/1` has one.

  An answer whose outcome has the `"result"` `"bad"` by then is left out; one that is called bad later is taken back, where the memory can. That
  is all an outcome does here, and the text does not hold it.

  An answer of a run that had read text from strangers (`Cascode.System2.Guard`) is left out, so that nothing they said becomes a memory by itself: what the
  person wrote is kept, and `left_out/0` stands for the answer. `note` keeps more, after a person's yes.

  Options: `:idle` (ms, default 2,000), `:person` (who writes, default `"The person"`) and `:said_chars`, the most that is kept of each side
  (default 3000; whoever reads the same ledger into Graphboard gives that the same number).
  """

  alias Cascode.System2.Guard

  @typedoc "`text` is the exchange in words, `asked` what the person wrote, `at` when, `seq` the decision's place in the ledger."
  @type turn :: %{seq: integer, at: DateTime.t(), asked: String.t(), text: String.t()}

  @doc """
  The hooks. `remember` is given the turns, oldest first; after `{:error, _}` it gets them again at the next quiet time. `forget` is given the
  `seq` of an answer called bad after it was remembered.

  The process behind the hooks is linked to the caller and holds what waits in memory: what was said just before a stop is in the ledger only.
  """
  @spec hooks(keyword, ([turn] -> {:ok, term} | {:error, term}), (integer -> term)) :: [{String.t(), pid}]
  def hooks(opts, remember, forget \\ fn _seq -> :ok end) do
    s = %{
      idle: opts[:idle] || 2_000,
      person: opts[:person] || "The person",
      most: opts[:said_chars] || 3000,
      remember: remember,
      forget: forget,
      said: %{},
      bad: []
    }

    pid = spawn_link(fn -> loop(s, :infinity) end)
    for event <- ~w(UserPromptSubmit PostDecision PostOutcome), do: {event, pid}
  end

  defp loop(s, wait) do
    receive do
      {:cascode, %{"event" => "UserPromptSubmit"}} ->
        loop(s, :infinity)

      {:cascode, %{"event" => "PostDecision"} = decision} ->
        loop(%{s | said: Map.merge(s.said, turn(decision, s))}, s.idle)

      {:cascode, %{"event" => "PostOutcome", "decision" => seq, "outcome" => %{"result" => "bad"}}} ->
        if is_map_key(s.said, seq),
          do: loop(%{s | said: Map.delete(s.said, seq)}, wait),
          else: loop(%{s | bad: [seq | s.bad]}, s.idle)

      {:cascode, _} ->
        loop(s, wait)
    after
      wait ->
        s
        |> remembered()
        |> forgotten()
        |> then(&loop(&1, if(&1.said == %{} and &1.bad == [], do: :infinity, else: s.idle)))
    end
  end

  # what the memory did not take, and what it did not take back, waits for the next quiet time
  defp remembered(%{said: said} = s) when said == %{}, do: s

  defp remembered(s) do
    case s.said |> Enum.sort() |> Enum.map(&elem(&1, 1)) |> s.remember.() do
      {:error, _} -> s
      _ -> %{s | said: %{}}
    end
  end

  defp forgotten(s), do: %{s | bad: Enum.filter(s.bad, &match?({:error, _}, s.forget.(&1)))}

  defp turn(
         %{"seq" => seq, "input" => %{"text" => asked}, "by" => %{"text" => answer}, "action" => action} = decision,
         s
       )
       when is_binary(action) and is_binary(asked) and is_binary(answer) do
    at = DateTime.utc_now()
    answer = if Guard.names(decision) == [], do: answer, else: left_out()
    %{seq => %{seq: seq, at: at, asked: asked, text: text(at, s.person, asked, answer, s.most)}}
  end

  defp turn(_, _s), do: %{}

  @doc "What stands for an answer that is not remembered. Whoever reads the same ledger into the same memory has to write the same."
  def left_out, do: "(left out, since it had read text from strangers)"

  @doc "An exchange in the words that a memory is given. Graphboard's reader of a ledger writes the same, so what is read from there again is the same document."
  def text(at, person, asked, answer, most \\ 3000),
    do:
      "On #{Calendar.strftime(at, "%Y-%m-%d %H:%M UTC")} #{person} wrote: #{cut(asked, most)}\nThe assistant answered: #{cut(answer, most)}"

  defp cut(text, most),
    do: if(String.length(text) > most, do: String.slice(text, 0, most) <> " [cut]", else: text)
end
