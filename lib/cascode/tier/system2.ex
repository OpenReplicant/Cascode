defmodule Cascode.Tier.System2 do
  @moduledoc """
  The System 2 tier: an LLM agent, asked when every tier before it abstained. The agent's loop is Cascode's own, or a
  harness's over the Agent Client Protocol (`:backend`).

      {Cascode.Tier.System2,
       gateway: "http://127.0.0.1:8090/v1", api_key: key, private_key: local_key, recipes: "recipes.json",
       workspace: "path/to/files", skills: "priv/skills", steps: 20, tokens: 200_000, time: 900_000}

  With `:actions` (a list of names) the agent must end with one of them and a confidence, and that is the decision;
  without, the decision is `"reply"` with no confidence. Either way `by` holds `run` (the run's entry in the ledger), what
  the agent said (`text`), the `model`, the `class` and `profile` when there are recipes, and what the decision took,
  sub-agents included: `steps`, `tokens`, `cost` (`nil` when a model has no price) and `ms`. An answer is also recorded as a `candidate`: something a skill could be made from once it is judged. No
  tier learns from a candidate; `Cascode.teach/4` is how an answer reaches them. A run that fails, passes a cap or ends
  without a listed action abstains; `by` holds the same, with the `reason`.

  An input of `"text"` and `"earlier"`, the exchanges before it, oldest first, each `%{"text" => ..., "reply" => ...}` or the
  number of its decision in this loop's ledger (the model then gets it as it had it, its calls included), goes to
  the model as the conversation it is, when there are no `:actions` and the loop is Cascode's own. Any other input is one
  message: its `"text"` when it has nothing else, or the whole of it as JSON.

  **A sub-agent that is started first.** When a tier before this one says so (`Cascode.Tier.Skills`, `:starts`), the run
  begins with the call of `delegate` that the model would have made, with the message as the brief: same hooks, caps, privacy
  and records, and only if the run has that tool. The model then goes on from its report; a program gets it in its task.
  When it failed, the model starts as if nothing had been. A private message is not handed to a delegate that has a tool which `sends`: a model writes that
  brief so that it holds nothing private, and a step cannot.

  **Private tasks.** A task is private unless its input says `"private" => false`. A private task, and every sub-agent
  it starts, is held to the models of local providers: each call to a model is checked as it leaves, and goes with a
  key of its own that the gateway should hold to them too. No profile, recipe or delegate can change that. A task that
  is not private may use a model outside, so it gets no source that may hold private data (`:open`). `"private"`, and
  `"class"` when there are recipes, say how to treat the task; the agent does not see them.

  **Labels** (`labels: true`; off, all above holds as said). What a run holds is labelled by where it came from: a
  source is private unless it is said to be open (`:open` for `:workspace` and `:recall`, `for` with `:open` for a tool
  of the catalog), and a run is as private as the most private thing that went into it. A program decides, never a model.

  - Cascode's own loop on a local model reads private sources also in a run that is not private. It is then held to
    local models from its start, and is private from the moment one of them answers, or a sub-agent's report does:
    entry `private`, and the decision's `by` has `"private" => true`.
  - A sub-agent or tool is outside when its model is, when its backend is not `for` private tasks, when it `sends`, or
    when a tool of the catalog is not for private tasks. It is called only while the run is not private, else the model
    is told why not. Outside, a sub-agent gets only its brief: no `ledger` tool, nothing private, never in place.
  - An agent with tools of its own (any backend but Cascode's loop) reports as private unless it is `for: [:open]`.
  - What goes out is in the ledger first, entry `sent` (`Cascode.sent/1`).

  **Text from strangers** (`guard: true`, the default). Once a run has read text that is said to be by strangers (`untrusted`), what acts outside or writes to
  memory waits for a person's yes, and its answer holds no picture and no address of the model's own making. `Cascode.System2.Guard` has the rules.

  Options of this tier, which its delegates share:

  - `:gateway` (an OpenAI-compatible `http://` address ending in `/v1`), the only way to a model; `:api_key`, and with
    it `:private_key`, the one for runs held to local models;
  - `:recipes`, a table (a JSON file's path, or a map) that picks the model, the tools and the caps by the input's
    `"class"` (`Cascode.System2.Recipes`), and `:profile`, the one in force in place of the table's;
  - `:local`, the local providers, when there is no table to name them: `["local-llm"]` for `local-llm/...`;
  - `:think_models` (default `[]`): the models that take a limit on thinking, by name or by provider, for `:think_tokens`;
  - `:unmarked` (default `:private`): what a task is when its input does not say; `:open` is the other.
  - `:labels` (default `false`): as above. Not with `unmarked: :open`;
  - `:guard` (default `true`): as above. `false` marks, asks and takes out nothing. A function in its place is what asks: it is given the event of
    `PreToolUse` and returns `:ok` or `{:block, reason}`. `Cascode.Session` gives one that asks its person; without any, the answer is no.

  Options of this tier and of each of its `:delegates`:

  - `:class`, when the input names none, or `:model`, when there is no class; and `:request` (fields set on every chat
    request, such as `%{"temperature" => 0.6}`);
  - `:think_tokens`, the most that the model thinks before a reply: a number, or `[first: 60, tools: 0, last: 200]` by the kind of step
    (`Cascode.System2.Think`). Without it nothing about it is sent. Only where Cascode calls the model, and only one of `:think_models`;
  - `:choice`, a model that a person chose (a session's setting `"model"`): it takes the place of the model or the recipe's for each task
    that may go to it, so a private task keeps to a local one. A sub-agent with a model or a class of its own keeps that;
  - `:tools`, the names of the tools it gets, of those there are (default all);
  - `:open` (default `[]`): which of `:workspace` and `:recall` hold nothing private, so that a task that is not
    private may read them;
  - `:untrusted` (default `[]`): which of `:workspace` and `:recall` hold text that strangers can write, or `true` when all that it reads or reports
    may be theirs, as of a delegate that runs elsewhere and reads the web;
  - `:backend`, `{module, opts}` (`Cascode.System2.Backend`): what runs the loop. Default `{Cascode.System2.Loop, []}`;
    `{:acp, opts}` hands it to a harness over the Agent Client Protocol: Goose, or Claude Code for Anthropic's own models
    (`Cascode.System2.Backend.harness/2`; with `:recipes`, which choose the model later, Goose). `Cascode.System2.OpenCode` and
    `Cascode.System2.QwenCode` are there too. A sub-agent may have another than the one that asks it;
  - `:prompt` (the system prompt, in place of the default), `:skills` (a folder of skills, listed by description);
  - `:workspace` (a folder `read` may read), `:denied` (starts of names it may not, default `.env`, `.git`, `.ssh`);
  - `:outcomes` (default `false`): whether the `ledger` tool shows how past decisions came out and what was taught. On,
    System 2 can learn from them, and can copy a graded answer, so leave it off in anything that measures it;
  - `:recall` and `:note`, functions of one string returning `{:ok, text}` or `{:error, text}`;
  - `:remind`, a function like `:recall`, asked with the input's `"text"` (a sub-agent's: its brief) before the model's
    first turn. One of two arguments is also given the exchanges that the model has before it in the conversation, `[{seq, text}]`, to leave them out
    (`Cascode.System2.Graphboard.remind/1`). What it returns goes with the task, as a step `remind` in the ledger; `{:ok, ""}` adds nothing. It needs a
    backend that is a loop in Elixir, and `:recall` in `:open` covers it too. `:remind_chars` is the most of it that the model
    sees (default 4000, or `:result_chars` if that is less);
  - `:remind_open`, with `:labels`: what reminds a run that is not private, in place of `:remind`. It must return open
    things only, such as `Cascode.System2.Graphboard.remind/1` with `:visibility`, and the run stays open. A private run
    is reminded by `:remind`;
  - `:now`, a function of `[private:, said:]` that returns text on what is active now (`Cascode.Now.text/2`), which goes with
    the task as `:remind`'s does, as a step `now`. A session with a picture of now sets it. Asked for a task that is not private, it must
    give nothing that is; `said` is what the model has from the conversation. A sub-agent gets none unless given one;
  - `:today` (default `false`), whether the day and the time go with the task, by this machine's clock (`TZ`). A sub-agent
    is told only if it is `true` for it too;
  - `:delegates`, `%{"researcher" => [description: "...", ...]}`, each with any option of this
    part; the model, the backend, `:open` and `:outcomes` are this tier's unless given. One sees only its brief, in a
    context of its own. With `in_place: true` it goes on from the conversation instead: its prompt, its tools and its brief
    are put after the call that started it, and when it has reported all of that is taken away again and only the report
    stays. A model server with one slot then reads nothing twice, but what it reads fills the same context. Its tools are
    named in that text and called through `use_tool`, so that the list at the start of the prompt stays as it is. It has
    this tier's model and `:request`, a `:think_tokens` of its own, and Cascode's own loop, and no `:remind`, `:remind_open`, `:now`, `:catalog` or `:delegates`;
  - `:catalog`, the tools behind `find_tools`: `%{name:, description:, parameters:, example:, for:, run:}`, where `run`
    takes the arguments and returns `{:ok, text}` or `{:error, text}`. `for` lists the tasks that may use it:
    `:private` when it sends nothing outside this machine, `:open` when it returns nothing private. `untrusted: true` says that strangers write what it returns,
    and `acts: true` that it changes something, or sends something to somebody. With
    `sends: true`, a tool for private tasks does send what it is given outside, such as a web search; a run that has one
    may have no other tool but `file_gap`, and no `:remind` or `:now`, or the tier does not start. So all that can leave is the
    task it was given: make it a delegate, whose task is its brief. A tool that `:tools` or the recipe names is
    advertised by itself, and needs no `find_tools`. `Cascode.System2.MCP` makes an entry from a tool of an MCP server;
  - the caps of a run: `:steps` (model calls, default 20; the last is told to answer), `:tokens` (read and written, all
    calls together, default 200,000) and `:time` (ms, default 900,000). A delegate has caps of its own, within the time
    of the run that started it;
  - `:result_chars` (the most of a tool's result the model sees, default 8000), `:exchange_chars` (the most of one that is
    left of it for the messages after, default 3000) and `:context`, the context manager's settings (`Cascode.System2.Context`);
  - `:find`, how `read` searches (`Cascode.System2.Find`), such as `[places: 14, each: 4]`;
  - `:strays` (default 3): so many calls in a row of tools that are not its own end the run.
  """
  @behaviour Cascode.Tier

  alias Cascode.{Ledger, Trace}
  alias Cascode.System2.{Guard, Loop, Recipes, Run}

  @impl true
  def init(opts, _taught), do: {:ok, Run.options!(opts)}

  @impl true
  def decide(input, opts, ledger, tried \\ []) do
    class = if opts.recipes, do: input["class"]
    opts = %{opts | hooks: Trace.with_here(opts.hooks)}

    case Run.for_task(%{opts | ledger_path: ledger.path}, Recipes.private?(input, opts.unmarked), class) do
      {:ok, opts} ->
        opts = Map.put(opts, :strangers, strangers(input, opts, ledger))
        run(input, opts, ledger, put(%{"input" => input}, "start", Enum.find_value(tried, & &1["start"])))

      {:error, reason} ->
        {:ok, _, ledger} = Ledger.append(ledger, %{"kind" => "run_end", "reason" => reason})
        {{:abstain, %{"reason" => reason} |> put("class", class)}, ledger}
    end
  end

  # from where strangers' text came into what the run is given: the input says so, or an exchange before it, or the options
  defp strangers(_input, %{guard: false}, _ledger), do: []

  defp strangers(input, opts, ledger) do
    source = if is_binary(input["source"]), do: input["source"], else: "the input"
    earlier = if is_list(input["earlier"]), do: Enum.filter(input["earlier"], &is_integer/1), else: []
    before = for seq <- earlier, name <- ledger |> Ledger.fetch(seq) |> Guard.names(), do: name

    Enum.uniq(
      if(input["untrusted"] == true, do: [source], else: []) ++
        before ++ if(opts.untrusted == true, do: ["all it reads"], else: [])
    )
  end

  defp run(input, opts, ledger, about) do
    # how to treat it is not for the agent to see
    how = ["private" | if(opts.recipes, do: ["class"], else: [])]
    how = if input["untrusted"] == true, do: ["untrusted" | how], else: how
    {task, before} = task(Map.drop(input, how), opts, ledger)
    had = if before == [], do: [], else: had(input["earlier"], opts, ledger)
    owner = self()
    record = fn entry -> Run.ask(owner, {:record, entry}) end

    {pid, ref} =
      spawn_monitor(fn -> exit({:ran, Run.run(task, opts, about, record, %{messages: before, earlier: had})}) end)

    {result, ends, ledger} = serve(pid, ref, ledger, [])
    {ends, marks} = Enum.split_with(ends, &(&1["kind"] == "run_end"))
    private = Enum.filter(marks, &(&1["kind"] == "private"))
    by = %{"model" => opts.model} |> Map.merge(took(ends)) |> put("class", opts.class)
    by = if private == [], do: by, else: Map.put(by, "private", true)
    names = Enum.uniq(opts.strangers ++ untrusted(marks, result))
    by = if names == [], do: by, else: Map.put(by, "untrusted", names)
    by = if opts.class, do: Map.put(by, "profile", opts.profile), else: by

    with {:ok, text, run} <- result,
         by = Map.merge(by, %{"run" => run, "text" => text}),
         {:answer, action, confidence, text} <- answer(text, opts.actions, by) do
      by = %{by | "text" => text}
      answer = %{"action" => action, "confidence" => confidence, "text" => text}

      {:ok, _, ledger} =
        Ledger.append(ledger, %{"kind" => "candidate", "run" => run, "input" => input, "answer" => answer})

      {{:answer, action, confidence, by}, ledger}
    else
      {:error, reason, run} -> {{:abstain, Map.merge(by, %{"run" => run, "reason" => reason})}, ledger}
      {:crashed, reason} -> {{:abstain, Map.put(by, "reason", reason)}, ledger}
      {:no_action, by} -> {{:abstain, Map.put(by, "reason", "its answer names no listed action")}, ledger}
    end
  end

  # what came into the run itself; a sub-agent's has come to it by the sub-agent's name. A run that crashed does not say which it was
  defp untrusted(marks, result) do
    for %{"kind" => "untrusted", "run" => run, "from" => from} <- Enum.reverse(marks),
        elem(result, 0) == :crashed or run == elem(result, 2),
        do: from
  end

  # what the runs of one decision took together. The first to start is the last to end, and its time holds the others'
  defp took(ends) do
    sum = fn key -> ends |> Enum.map(&(&1[key] || 0)) |> Enum.sum() end
    cost = if ends != [] and Enum.all?(ends, & &1["cost"]), do: sum.("cost")
    ms = if ends != [], do: hd(ends)["ms"]
    %{"steps" => sum.("steps"), "tokens" => sum.("tokens"), "cost" => cost, "ms" => ms}
  end

  defp put(map, _key, nil), do: map
  defp put(map, key, value), do: Map.put(map, key, value)

  # the run works in its own process; its steps are appended here, by the ledger's one writer, which keeps the ends of
  # the run and its sub-agents, last first, and what says that something private or by strangers came in
  defp serve(pid, ref, ledger, ends) do
    receive do
      {:ask, from, {:record, entry}} ->
        {:ok, seq, ledger} = Ledger.append(ledger, entry)
        Run.answer(from, seq)
        serve(pid, ref, ledger, if(entry["kind"] in ~w(run_end private untrusted), do: [entry | ends], else: ends))

      {:cascode, :interrupt, heard} ->
        send(pid, {:told, {:interrupt, heard}})
        serve(pid, ref, ledger, ends)

      {:cascode, :run, message} ->
        send(pid, {:told, message})
        serve(pid, ref, ledger, ends)

      {:DOWN, ^ref, _, _, {:ran, result}} ->
        {result, ends, ledger}

      {:DOWN, ^ref, _, _, reason} ->
        why = "the run crashed: " <> String.slice(Exception.format_exit(reason), 0, 500)
        {:ok, _, ledger} = Ledger.append(ledger, %{"kind" => "run_end", "reason" => why})
        {{:crashed, why}, ends, ledger}
    end
  end

  defp task(%{"text" => text} = input, _opts, _ledger) when map_size(input) == 1 and is_binary(text), do: {text, []}

  # a conversation goes to the model as one. With `:actions` the input is something to decide on, not to go on with, and a
  # backend that is a program takes one text
  defp task(
         %{"text" => text, "earlier" => [_ | _] = earlier} = input,
         %{actions: nil, backend: {Loop, _}} = opts,
         ledger
       )
       when map_size(input) == 2 and is_binary(text) do
    if Enum.all?(earlier, &exchange?/1),
      do: {text <> cut_off(List.last(earlier), opts, ledger), exchanges(earlier, opts, ledger)},
      else: {Cascode.JSON.encode!(input), []}
  end

  defp task(input, _opts, _ledger), do: {Cascode.JSON.encode!(input), []}

  defp exchange?(%{"text" => text, "reply" => reply}), do: is_binary(text) and is_binary(reply)
  defp exchange?(seq), do: is_integer(seq)

  # one given by its number goes as the model had it, with what it looked up; the server has read that already. What was
  # private stays out of a run that is not
  defp exchanges(earlier, opts, ledger) do
    Enum.flat_map(earlier, fn
      %{"text" => text, "reply" => reply} -> [said("user", text), said("assistant", reply)]
      seq -> ledger |> Ledger.fetch(seq) |> exchange(opts, ledger)
    end)
  end

  # which of them the model has, by number and what was asked
  defp had(earlier, opts, ledger) do
    for seq <- earlier,
        is_integer(seq),
        entry = Ledger.fetch(ledger, seq),
        exchange(entry, opts, ledger) != [],
        do: {seq, entry["input"]["text"]}
  end

  defp exchange(%{"kind" => "decision", "input" => %{"text" => text} = input} = decision, opts, ledger) do
    by = decision["by"] || %{}
    run = by["run"]

    cond do
      not opts.private and (Recipes.private?(input, opts.unmarked) or by["private"] == true) -> []
      messages = run && (Ledger.run_end(ledger, run) || %{})["messages"] -> messages
      true -> [said("user", text), said("assistant", by["text"] || "(no answer: #{by["reason"] || "none"})")]
    end
  end

  defp exchange(_, _opts, _ledger), do: []

  # what was not heard of the reply before, when that was stopped: beside the new message, where the model takes it up
  defp cut_off(seq, opts, ledger) when is_integer(seq) do
    decision = Ledger.fetch(ledger, seq)
    run = decision["by"]["run"]
    ended = if(run, do: Ledger.run_end(ledger, run)) || %{}

    if ended["cut_off"] == true and exchange(decision, opts, ledger) != [] do
      notes = [
        ended["unsaid"] && "Not heard of it: \"#{ended["unsaid"]}\" Say that only if it still matters.",
        ended["doing"] && "You were using #{Enum.join(ended["doing"], ", ")}: that may have been done or not."
      ]

      "\n\n[You were cut off in your last reply. #{notes |> Enum.filter(& &1) |> Enum.join(" ")}]"
    else
      ""
    end
  end

  defp cut_off(_earlier, _opts, _ledger), do: ""

  defp said(role, text), do: %{"role" => role, "content" => text}

  defp answer(text, nil, _by), do: {:answer, "reply", nil, text}

  defp answer(text, actions, by) do
    with [_ | _] = found <- Regex.scan(~r/\{[^{}]*"action"[^{}]*\}/, text),
         last = found |> List.last() |> hd(),
         {:ok, %{"action" => action} = answer} <- Cascode.JSON.decode(last),
         true <- action in actions do
      c = answer["confidence"]
      # the line is for the loop: whoever reads the words does not need it. One that is all there is stays
      words = String.trim(text)

      said =
        if String.ends_with?(words, last), do: words |> String.replace_suffix(last, "") |> String.trim(), else: words

      {:answer, action, if(is_number(c) and c >= 0 and c <= 1, do: c), if(said == "", do: words, else: said)}
    else
      _ -> {:no_action, by}
    end
  end
end
