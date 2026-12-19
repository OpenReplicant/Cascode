defmodule Cascode.System2.Loop do
  @moduledoc """
  System 2's loop in Elixir, with no harness: asks the model, runs the tools it calls one after another, and asks again
  until it answers without calling one. That last text is the answer.

  A failed request ends the run; trying again is the gateway's to do. Options: `:output`, the most tokens a reply may be
  (default 8192).
  """
  @behaviour Cascode.System2.Backend

  alias Cascode.JSON

  @impl true
  def run(run, opts) do
    request = %{"model" => run.model, "stream" => true, "max_tokens" => opts[:output] || 8192}
    request = if run.tools == [], do: request, else: Map.put(request, "tools", run.tools)
    turn(run, request, [%{"role" => "user", "content" => run.task}], 1)
  end

  defp turn(run, request, messages, n) do
    with {:ok, reply} <- run.ask.(Map.put(request, "messages", messages)) do
      case reply do
        %{"tool_calls" => [_ | _] = calls} ->
          # ids of our own: the same conversation is then the same text, and the model server's cache holds
          calls = for {c, i} <- Enum.with_index(calls, 1), do: Map.put(c, "id", "call_#{n}_#{i}")
          results = for c <- calls, do: result(c["id"], run.call.(c["name"], arguments(c["arguments"])))
          turn(run, request, messages ++ [said(reply["text"], calls) | results], n + 1)

        %{"finish" => "length"} ->
          {:error, "the model's answer was cut off"}

        %{"text" => text} ->
          if String.trim(text) == "",
            do: {:error, "the model ended without an answer"},
            else: {:ok, String.trim(text)}
      end
    end
  end

  defp said(text, calls) do
    calls = for c <- calls, do: %{"id" => c["id"], "type" => "function", "function" => Map.delete(c, "id")}
    %{"role" => "assistant", "content" => text, "tool_calls" => calls}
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
