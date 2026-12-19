defmodule Cascode.Tier.System2 do
  @moduledoc """
  The System 2 tier: an LLM agent behind the Agent Client Protocol, asked when every tier before it abstained.

      {Cascode.Tier.System2,
       gateway: "http://127.0.0.1:8090/v1", api_key: key, model: "local-llm/qwen4-35b-a3b",
       workspace: "path/to/files", skills: "priv/skills", steps: 20, tokens: 200_000, time: 900_000}

  With `:actions` (a list of names) the agent must end with one of them and a confidence, and that is the decision;
  without, the decision is `"reply"` with no confidence. Either way `by` holds the run's entry in the ledger and what the
  agent said. An answer is also recorded as a `candidate`: something a skill could be made from once it is judged. No
  tier learns from a candidate; `Cascode.teach/4` is how an answer reaches them. A run that fails, passes a cap or ends
  without a listed action abstains, and its `run_end` says why.

  Options, for this tier and for each of its `:delegates`:

  - `:gateway` (an OpenAI-compatible `http://` address ending in `/v1`), `:model`, `:api_key`, and `:request` (fields
    set on every chat request, such as `%{"temperature" => 0.6}`);
  - `:backend`, `{module, opts}`, default `{Cascode.System2.OpenCode, []}`;
  - `:prompt` (the system prompt, in place of the default), `:skills` (a folder of skills, listed by description);
  - `:workspace` (a folder `read` may read), `:denied` (starts of names it may not, default `.env`, `.git`, `.ssh`);
  - `:outcomes` (default `false`): whether the `ledger` tool shows how past decisions came out and what was taught. On,
    System 2 can learn from them, and can copy a graded answer, so leave it off in anything that measures it;
  - `:recall` and `:note`, functions of one string returning `{:ok, text}` or `{:error, text}`;
  - `:delegates`, `%{"researcher" => [description: "...", ...]}`, each with any option here; the gateway, its key, the
    model and the backend are this tier's unless given;
  - `:catalog`, the tools behind `find_tools`: `%{name:, description:, parameters:, example:, run:}`, where `run` takes
    the arguments and returns `{:ok, text}` or `{:error, text}`;
  - the caps of a run: `:steps` (model calls, default 20; the last is told to answer), `:tokens` (read and written, all
    calls together, default 200,000) and `:time` (ms, default 900,000). A delegate has caps of its own, within the time
    of the run that started it;
  - `:result_chars` (the most of a tool's result the model sees, default 8000) and `:context`, the context manager's
    settings (`Cascode.System2.Context`).
  """
  @behaviour Cascode.Tier

  alias Cascode.Ledger
  alias Cascode.System2.Run

  @impl true
  def init(opts, _taught), do: {:ok, Run.options!(opts)}

  @impl true
  def decide(input, opts, ledger) do
    opts = %{opts | ledger_path: ledger.path}
    owner = self()
    record = fn entry -> Run.ask(owner, {:record, entry}) end
    {pid, ref} = spawn_monitor(fn -> exit({:ran, Run.run(task(input), opts, %{"input" => input}, record)}) end)
    {result, ledger} = serve(pid, ref, ledger)

    with {:ok, text, run} <- result, {:answer, action, confidence} <- answer(text, opts.actions) do
      answer = %{"action" => action, "confidence" => confidence, "text" => text}

      {:ok, _, ledger} =
        Ledger.append(ledger, %{"kind" => "candidate", "run" => run, "input" => input, "answer" => answer})

      {{:answer, action, confidence, %{"run" => run, "text" => text}}, ledger}
    else
      _ -> {:abstain, ledger}
    end
  end

  # the run works in its own process; its steps are appended here, by the ledger's one writer
  defp serve(pid, ref, ledger) do
    receive do
      {:ask, from, {:record, entry}} ->
        {:ok, seq, ledger} = Ledger.append(ledger, entry)
        Run.answer(from, seq)
        serve(pid, ref, ledger)

      {:DOWN, ^ref, _, _, {:ran, result}} ->
        {result, ledger}

      {:DOWN, ^ref, _, _, reason} ->
        why = "the run crashed: " <> String.slice(Exception.format_exit(reason), 0, 500)
        {:ok, _, ledger} = Ledger.append(ledger, %{"kind" => "run_end", "reason" => why})
        {:crashed, ledger}
    end
  end

  defp task(%{"text" => text} = input) when map_size(input) == 1 and is_binary(text), do: text
  defp task(input), do: Cascode.JSON.encode!(input)

  defp answer(_text, nil), do: {:answer, "reply", nil}

  defp answer(text, actions) do
    with [_ | _] = found <- Regex.scan(~r/\{[^{}]*"action"[^{}]*\}/, text),
         {:ok, %{"action" => action} = answer} <- found |> List.last() |> hd() |> Cascode.JSON.decode(),
         true <- action in actions do
      c = answer["confidence"]
      {:answer, action, if(is_number(c) and c >= 0 and c <= 1, do: c)}
    else
      _ -> :no_action
    end
  end
end
