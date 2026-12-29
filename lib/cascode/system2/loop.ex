defmodule Cascode.System2.Loop do
  @moduledoc """
  System 2's loop in Elixir, with no harness: asks the model, runs the tools it calls one after another, and asks again
  until it answers without calling one. That last text is the answer.

  Four things keep a small model going, or stop it, where it would else fail:

  - one that ends without a word after a tool is asked once to say what came of it;
  - a call that returned the same three times on end is not run a fourth time: the model is told that it has the answer;
  - what a person says while it works (`Cascode.add/2`) goes with the next request, or has it go on when it had ended;
  - a reply that is stopped (`Cascode.interrupt/2`) stands in the conversation as far as it was heard (`Cascode.System2.Run`).

  A failed request ends the run; trying again is the gateway's to do. Options: `:output`, the most tokens a reply may be
  (default 8192).
  """
  @behaviour Cascode.System2.Backend

  alias Cascode.JSON
  alias Cascode.System2.Reply

  @impl true
  def run(run, opts) do
    request = %{"model" => run.model, "stream" => true, "max_tokens" => opts[:output] || 8192}
    request = if run.tools == [], do: request, else: Map.put(request, "tools", run.tools)
    turn(run, request, run.messages, %{said: [], last: nil, times: 0, asked: false})
  end

  @again "You have made this very call three times, and it returned the same each time. Use that, or say what is missing."
  @silent "[You used a tool and said nothing. Say in a sentence what came of it.]"

  defp turn(run, request, messages, st) do
    messages = messages ++ added(run)

    with {:ok, reply} <- run.ask.(Map.put(request, "messages", messages)) do
      case reply do
        %{"tool_calls" => [_ | _] = calls} ->
          # ids of our own: the same conversation is then the same text, and the model server's cache holds
          n = length(messages)
          calls = for {c, i} <- Enum.with_index(calls, 1), do: Map.put(c, "id", "call_#{n}_#{i}")
          {results, st} = Enum.map_reduce(calls, st, &call(run, &1, &2))
          turn(run, request, messages ++ [Reply.message(reply["text"], calls) | results], st)

        %{"finish" => "length"} ->
          {:error, "the model's answer was cut off"}

        %{"text" => text} ->
          ended(run, request, messages, String.trim(text), st)
      end
    end
  end

  defp ended(run, request, messages, "", st) do
    if not st.asked and match?(%{"role" => "tool"}, List.last(messages)),
      do: turn(run, request, messages ++ [%{"role" => "user", "content" => @silent}], %{st | asked: true}),
      else: {:error, "the model ended without an answer"}
  end

  defp ended(run, request, messages, text, st) do
    st = %{st | said: st.said ++ [text]}

    case added(run) do
      [] -> {:ok, Enum.join(st.said, "\n\n")}
      more -> turn(run, request, messages ++ [%{"role" => "assistant", "content" => text} | more], st)
    end
  end

  defp added(run), do: for(text <- run.added.(), do: %{"role" => "user", "content" => text})

  defp call(run, c, st) do
    this = {c["name"], c["arguments"]}

    if st.times >= 3 and match?({^this, _}, st.last) do
      {result(c["id"], @again), st}
    else
      text = run.call.(c["name"], arguments(c["arguments"]))
      # its own number in the ledger is no news
      last = {this, String.replace(text, ~r/\[ledger \d+\]\s*\z/, "")}
      {result(c["id"], text), %{st | last: last, times: if(last == st.last, do: st.times + 1, else: 1)}}
    end
  end

  defp result(id, text), do: %{"role" => "tool", "tool_call_id" => id, "content" => text}

  # what is not JSON goes to the tool as it is, which answers with the arguments it takes
  defp arguments(""), do: %{}

  defp arguments(text) do
    case JSON.decode(text) do
      {:ok, %{} = arguments} -> arguments
      _ -> text
    end
  end
end
