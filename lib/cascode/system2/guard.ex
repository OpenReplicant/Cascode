defmodule Cascode.System2.Guard do
  @moduledoc """
  What an agent may do once it has read text that a stranger can write: a web page, a paper, a mail, an issue, an event of another
  system. Such text may hold orders, and a model may take them for a person's. So a program, never a model, keeps count of what was read:

  1. **Marked.** What brings strangers' text says so, with `untrusted` (below). A run of System 2 is marked before such text reaches its model, and
     stays so. The mark goes with a sub-agent's brief and comes back with its report, and holds for the later messages of the conversation,
     also after a restart, until `Cascode.Session.new/1`. It is in the ledger: an entry `untrusted` (`run`, `from`), and `"untrusted" => names` in a
     sub-agent's `run` and in the decision's `by`.
  2. **Asked.** In a marked run a call that acts waits for a person's yes (`Cascode.Session.answer/4`), who sees what is to be sent and what was read. Where
     there is nobody to ask, the answer is no. Reading goes on without asking.
  3. **No links.** An answer of a marked run holds no picture, and no address but those that a person or a source gave. An
     address that the model put together itself may hold what it knows, and is fetched by whatever shows the answer. Those that stay are written
     out, so that `[your bank](https://elsewhere.example)` shows where it leads.

  It is on (`guard: true`, an option of `Cascode.Tier.System2`), and does nothing until something is marked. With `guard: false` nothing is marked,
  asked or taken out, so that the two can be compared.

  **What is marked**

  - `untrusted: true` on a tool of the `:catalog`: what it returns is by strangers, its errors too;
  - `:untrusted`, an option of System 2 and of each delegate: a list of `:workspace` (what `read` gives) and `:recall` (what `recall`, `remind` and
    `now` give), or `true` for a run that is marked from its start, as for an agent that runs elsewhere and has the web;
  - `"untrusted" => true` in an input or an event (`Cascode.Event`), which marks the run that decides on it. A sense of an environment takes it too
    (`docs/environments.md`), and an option of `Cascode.Source.Web` and `Cascode.Source.Files`;
  - `ledger`, by itself, when it shows something of a marked run.

  **What acts**

  - `note`;
  - a tool that `sends`, or is not `for` private tasks, and one with `acts: true`, for what changes something on this machine;
  - `delegate`, to an agent whose tools Cascode does not run, and to one with a tool that looks things up outside: the brief leaves this machine;
  - in an environment, an action that System 2 chose (`Cascode.Environment.Actions`).

  A tool that is `untrusted` and sends, and has no `acts`, looks something up, such as a web search. A sub-agent that has only such tools, and so
  holds nothing but its brief, uses them without asking: the brief is what was asked about.

  **What it does not do.** A tool that does not say what it is goes unguarded. A harness's own tools are not Cascode's, so nothing here can stop
  them. A marked answer can still be wrong, or say what the stranger wanted said. A person who says yes to everything is no guard. The steps of a run
  (`Cascode.Session.Turn`) hold what was read and said as it was: show them as plain text.
  """

  alias Cascode.JSON

  @nobody "it has read text from strangers, so a person has to say yes to this, and there is nobody here to ask"

  @doc "Checks a run's options: `:guard`, `:untrusted`, and what the tools of the catalog say."
  def check!(opts) do
    (is_boolean(opts.guard) or is_function(opts.guard, 1)) || raise ArgumentError, ":guard is true or false"

    (opts.untrusted == true or (is_list(opts.untrusted) and opts.untrusted -- [:workspace, :recall] == [])) ||
      raise ArgumentError, ":untrusted is true, or a list of :workspace and :recall"

    for t <- opts.catalog, key <- [:untrusted, :acts], t[key] not in [nil, true, false] do
      raise ArgumentError, "#{key} of the tool #{t[:name]} is true or false"
    end

    :ok
  end

  @doc "Whether what a call returned is by strangers. `as` is `\"remind\"` or `\"now\"` for what comes without a call."
  def stranger?("read", args, cfg) do
    # what is not JSON comes as it was written
    skills? = cfg.skills != nil and match?(%{"path" => "skills/" <> _}, args)
    from?(:workspace, cfg) and not skills?
  end

  def stranger?("recall", _args, cfg), do: from?(:recall, cfg)
  def stranger?(name, args, cfg), do: (tool(name, args, cfg) || %{})[:untrusted] == true

  defp from?(what, cfg), do: cfg.untrusted == true or what in cfg.untrusted

  @doc """
  The hook that asks about a call, when the run has read strangers' text (`names`, from where) and the call acts. It runs after the loop's own, and
  as one of them (`Cascode.Hooks`): a block is in the ledger, and one that crashes has said no.
  """
  def hooks(_name, _args, _cfg, []), do: []

  def hooks(name, args, cfg, _names) do
    ask = if is_function(cfg.guard), do: cfg.guard, else: fn _ -> {:block, @nobody} end
    if acts?(name, args, cfg), do: [{"PreToolUse", ask}], else: []
  end

  defp acts?("note", _args, _cfg), do: true

  defp acts?("delegate", args, cfg) do
    own = (is_map(args) && cfg.delegates[args["agent"]]) || []
    {backend, _} = own[:backend] || cfg.backend
    backend != Cascode.System2.Loop or Enum.any?(own[:catalog] || [], &looks_up?/1)
  end

  defp acts?(name, args, cfg) do
    case tool(name, args, cfg) do
      nil -> false
      %{acts: true} -> true
      tool -> outward?(tool) and not (looks_up?(tool) and only_brief?(cfg))
    end
  end

  @doc "Whether a tool of the catalog sends what it is given outside this machine, or may not be given what is private."
  def outward?(tool), do: tool[:sends] == true or :private not in tool.for

  defp looks_up?(tool), do: outward?(tool) and tool[:untrusted] == true and tool[:acts] != true

  # a sub-agent with nothing but look-ups: all that it could give away is its brief
  defp only_brief?(cfg) do
    others = for {name, _, _, _} <- Cascode.System2.Tools.specs(cfg), tool(name, %{}, cfg) == nil, do: name

    cfg.agent != nil and others -- ~w(file_gap find_tools use_tool) == [] and Enum.all?(cfg.catalog, &looks_up?/1) and
      not Enum.any?([:remind, :remind_open, :now], &cfg[&1])
  end

  defp tool(name, args, cfg), do: Enum.find(cfg.catalog, &(&1.name == called(name, args)))

  @doc "The tool that a call is of: `use_tool` has its name among the arguments."
  def called("use_tool", %{"name" => name}) when is_binary(name), do: name
  def called(name, _args), do: name

  @doc "Whether one of the entries `seqs` of a ledger is of a marked run, or about an input that is marked."
  def marked?(lines, seqs) do
    runs =
      for %{"seq" => seq, "entry" => e} <- lines, e["kind"] == "untrusted" or e["untrusted"], into: MapSet.new() do
        e["run"] || seq
      end

    Enum.any?(lines, fn %{"seq" => seq, "entry" => e} ->
      seq in seqs and
        (seq in runs or e["run"] in runs or names(e) != [] or match?(%{"input" => %{"untrusted" => true}}, e))
    end)
  end

  @doc "From where strangers' text came into a decision, by its entry."
  def names(%{"by" => %{"untrusted" => [_ | _] = names}}), do: names
  def names(_decision), do: []

  ## Addresses

  @address ~r{(?:[a-z][a-z0-9+.-]*://|\bwww\.|\bmailto:)[^\s<>"'`|\\]+}iu
  # the target of a link that stays on the page's own site, or no target at all, such as the `x` of `f[0](x)`
  @here ~S"(?!\s*//)[\w./#, -]*"
  @in_brackets ~S"(?:[^\[\]]|\[[^\[\]]*\])*"
  @gone "(an address was left out)"

  @doc "The addresses in a text that a person or a source wrote, added to those that are `known`."
  def seen(known, text), do: text |> addresses() |> Enum.into(known)

  @doc """
  The same for what a tool returned. An address that was in the call is the model's own, which an error may repeat, unless the call `sent` it: then it is
  where it would go already. What the `ledger` shows may be the model's own words too.
  """
  def seen(known, "ledger", _args, _text, _sent?), do: known

  def seen(known, name, args, text, sent?) do
    asked = [name | texts(args)]
    own = asked |> Enum.join("\n") |> plain()

    text
    |> addresses()
    |> Enum.reject(&String.contains?(own, plain(&1)))
    |> Enum.into(if(sent?, do: Enum.reduce(asked, known, &seen(&2, &1)), else: known))
  end

  @doc "The same for a conversation, as the model has it. What the assistant said on the way to a call was never looked at."
  def seen_in(known, messages) do
    calls =
      for %{"tool_calls" => [_ | _] = calls} <- messages, c <- calls, into: %{} do
        arguments = c["function"]["arguments"]

        {c["id"],
         {c["function"]["name"], with({:ok, args} <- JSON.decode(arguments), do: args, else: (_ -> arguments))}}
      end

    Enum.reduce(messages, known, fn
      %{"role" => "tool", "content" => text} = m, known ->
        {name, args} = calls[m["tool_call_id"]] || {"", nil}
        seen(known, name, args, text, false)

      %{"tool_calls" => [_ | _]}, known ->
        known

      %{"content" => text}, known ->
        seen(known, text)
    end)
  end

  defp texts(%{} = map), do: Enum.flat_map(map, fn {k, v} -> [to_string(k) | texts(v)] end)
  defp texts(list) when is_list(list), do: Enum.flat_map(list, &texts/1)
  defp texts(value), do: [to_string(value)]

  # an address may come back with its signs written otherwise
  defp plain(text) do
    Regex.replace(~r/%([0-9a-f]{2})/i, String.replace(text, "+", " "), fn _, hex ->
      Base.decode16!(hex, case: :mixed)
    end)
  end

  defp addresses(text), do: for([a] <- Regex.scan(@address, text), do: key(a))

  # an address without what does not tell it from another
  defp key(address),
    do:
      address
      |> trimmed()
      |> String.replace("&amp;", "&")
      |> String.replace(~r{^(https?://)?(www\.)?}i, "")
      |> String.trim_trailing("/")

  # without the mark that ends the sentence, or a bracket that was opened before it
  defp trimmed(address) do
    cut = String.replace(address, ~r/[.,;:!?*_~\]}]+$/u, "")
    count = fn sign -> cut |> String.split(sign) |> length() end

    cond do
      String.ends_with?(cut, ")") and count.(")") > count.("(") -> cut |> String.slice(0..-2//1) |> trimmed()
      cut != address -> trimmed(cut)
      true -> cut
    end
  end

  # as it was given, or the start of one, up to where a part of it ends
  defp known?(address, known) do
    key = key(address)

    key in known or
      Enum.any?(["/", "?", "#"], fn sign -> Enum.any?(known, &String.starts_with?(&1, key <> sign)) end)
  end

  @doc "A text of a marked run without its pictures, and with no address but those that are `known`."
  def clean(text, known) do
    target = fn address -> if known?(address, known), do: "(#{address})", else: @gone end

    # a picture is fetched as soon as it is shown
    text =
      Regex.replace(
        ~r/!\[#{@in_brackets}\]\s?(?:\((?:[^()]|\([^()]*\))*\)|\[[^\]]*\])/u,
        text,
        "(a picture was left out)"
      )

    # a link, with where it leads in plain sight
    link = ~r/\[(#{@in_brackets})\]\((?!#{@here}\))\s*<?((?:[^()\s>]|\([^()\s]*\))*)[^)]*\)/u
    text = Regex.replace(link, text, fn _, words, to -> "#{words} #{target.(to)}" end)

    # one whose target is on a line of its own
    text =
      Regex.replace(~r/^(\s{0,3}\[[^\]\n^][^\]\n]*\]:)\s*<?([^\s>]*[:\/\\&][^\s>]*)>?[ \t]*(?:["'(].*)?$/mu, text, fn _,
                                                                                                                      name,
                                                                                                                      to ->
        "#{name} #{target.(to)}"
      end)

    text =
      Regex.replace(@address, text, fn address ->
        own = trimmed(address)
        if known?(own, known), do: address, else: @gone <> String.replace_prefix(address, own, "")
      end)

    # what is left of a picture, a link or an element of HTML that was written some other way is none any more
    text = Regex.replace(~r/!(?=\[)/, text, "! ")
    text = Regex.replace(~r/\](?=\((?!#{@here}\)))/u, text, "] ")
    Regex.replace(~r/<(?=[a-z][\w-]*[\s\/])(?![\w-]+\s*\/?>)/iu, text, "< ")
  end
end
