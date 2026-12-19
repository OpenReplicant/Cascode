defmodule Cascode.FastPath do
  @moduledoc """
  Rule and tree fast-paths: data that decides an input, compiled to match clauses.

      %{"rules" => [%{"when" => condition, "action" => "ship", "confidence" => 0.9}, ...]}   # the first that holds
      %{"tree" => %{"if" => condition, "then" => node, "else" => node}}

  A tree's node is another `if`, an answer (`%{"action" => a, "confidence" => c}`, confidence 1.0 unless given) or
  `%{"abstain" => true}`. Rules abstain when none holds. Conditions are `Cascode.Condition`'s.

  `interpret/2` walks the data and is the reference. `compile/1` turns the same data into one module, whose clauses
  the BEAM compiler checks and optimises, and `decide/2` runs that. The data never becomes code by itself: only the
  shapes above are accepted, and every value in them goes in as a literal.

  The module is named by the hash of what it was compiled from, so equal fast-paths share one and a changed one never
  replaces code another loop is running. Modules are not unloaded; a node that compiles new versions without end
  would grow.
  """

  alias Cascode.Condition

  @enforce_keys [:module, :regexes]
  defstruct [:module, :regexes]

  @type t :: %__MODULE__{module: module, regexes: tuple}
  @type answer :: {:answer, String.t(), number} | :abstain

  @doc "Raises `ArgumentError` unless `data` is a well-formed fast-path."
  def check!(%{"rules" => rules} = d) when is_list(rules) and map_size(d) == 1, do: Enum.each(rules, &check_rule!/1)
  def check!(%{"tree" => node} = d) when map_size(d) == 1, do: check_node!(node)
  def check!(d), do: raise(ArgumentError, "a fast-path is {\"rules\": [...]} or {\"tree\": node}: #{inspect(d)}")

  @doc "Raises `ArgumentError` unless `rule` is well formed."
  def check_rule!(%{"when" => c, "action" => _} = r) do
    Condition.check!(c)
    check_answer!(Map.delete(r, "when"))
  end

  def check_rule!(r), do: raise(ArgumentError, "a rule needs \"when\" (a condition) and \"action\": #{inspect(r)}")

  defp check_node!(%{"if" => c, "then" => yes, "else" => no} = n) when map_size(n) == 3 do
    Condition.check!(c)
    check_node!(yes)
    check_node!(no)
  end

  defp check_node!(%{"abstain" => true} = n) when map_size(n) == 1, do: :ok
  defp check_node!(n), do: check_answer!(n)

  defp check_answer!(%{"action" => a} = n) when is_binary(a) do
    c = Map.get(n, "confidence", 1.0)

    if Map.keys(n) -- ["action", "confidence"] == [] and is_number(c) and c >= 0 and c <= 1,
      do: :ok,
      else: raise(ArgumentError, "an answer is an action and a confidence from 0 to 1: #{inspect(n)}")
  end

  defp check_answer!(n), do: raise(ArgumentError, "not an if, an answer or an abstain: #{inspect(n)}")

  @doc "Decides by walking the data."
  @spec interpret(map, map) :: answer
  def interpret(%{"rules" => rules}, input) do
    Enum.find_value(rules, :abstain, fn r -> if Condition.matches?(input, r["when"]), do: answer(r) end)
  end

  def interpret(%{"tree" => node}, input), do: walk(node, input)

  defp walk(%{"if" => c} = n, input), do: walk(if(Condition.matches?(input, c), do: n["then"], else: n["else"]), input)
  defp walk(n, _), do: answer(n)

  defp answer(%{"abstain" => true}), do: :abstain
  defp answer(n), do: {:answer, n["action"], Map.get(n, "confidence", 1.0)}

  @doc "Compiles a fast-path to match clauses; raises `ArgumentError` if it is not well formed."
  @spec compile(map) :: t
  def compile(data) do
    check!(data)
    fields = leaves(data)
    paths = fields |> Enum.map(& &1["field"]) |> Enum.uniq()
    matches = fields |> Enum.filter(&Map.has_key?(&1, "matches")) |> Enum.uniq()

    # this compiler's own hash is part of the name: a new version of it must not find the old one's modules
    id = :crypto.hash(:sha256, :erlang.term_to_binary({__MODULE__.module_info(:md5), data}, [:deterministic]))
    module = Module.concat(__MODULE__, "M" <> Base.encode16(id, case: :lower))

    # one process compiles a module, the others wait for it
    :global.trans({module, self()}, fn ->
      Code.ensure_loaded?(module) || Module.create(module, body(data, paths, matches), file: "fast_path", line: 1)
    end)

    %__MODULE__{module: module, regexes: matches |> Enum.map(&Regex.compile!(&1["matches"], "u")) |> List.to_tuple()}
  end

  @doc "Decides by the compiled clauses."
  @spec decide(t, map) :: answer
  def decide(%__MODULE__{module: module, regexes: regexes}, input), do: module.decide(input, regexes)

  # every field condition in the data
  defp leaves(%{"rules" => rules}), do: Enum.flat_map(rules, &leaves(&1["when"]))
  defp leaves(%{"tree" => node}), do: leaves(node)
  defp leaves(%{"if" => c, "then" => yes, "else" => no}), do: leaves(c) ++ leaves(yes) ++ leaves(no)
  defp leaves(%{"all" => cs}), do: Enum.flat_map(cs, &leaves/1)
  defp leaves(%{"any" => cs}), do: Enum.flat_map(cs, &leaves/1)
  defp leaves(%{"not" => c}), do: leaves(c)
  defp leaves(%{"field" => _} = c), do: [c]
  defp leaves(_), do: []

  # decide(input, regexes): first each field and each regular expression to a variable, then the clauses, whose
  # guards read only those variables. A guard cannot look a path up or run a regular expression.
  defp body(data, paths, matches) do
    vars = paths |> Enum.with_index() |> Map.new(fn {p, i} -> {p, Macro.var(:"f#{i}", __MODULE__)} end)
    found = matches |> Enum.with_index() |> Map.new(fn {c, i} -> {c, Macro.var(:"m#{i}", __MODULE__)} end)

    lookups = for p <- paths, do: quote(generated: true, do: unquote(vars[p]) = unquote(lookup(p)))

    runs =
      for {c, i} <- Enum.with_index(matches) do
        quote generated: true do
          unquote(found[c]) = Cascode.Condition.finds?(elem(regexes, unquote(i)), unquote(vars[c["field"]]))
        end
      end

    quote generated: true do
      @moduledoc false
      def decide(input, regexes) do
        _ = {input, regexes}
        unquote_splicing(lookups ++ runs)
        unquote(clauses(data, {vars, found}))
      end
    end
  end

  # "a.b" is case input do %{"a" => %{"b" => v}} -> v; _ -> :missing end
  defp lookup(path) do
    v = Macro.var(:v, __MODULE__)
    pattern = path |> String.split(".") |> Enum.reverse() |> Enum.reduce(v, fn k, p -> {:%{}, [], [{k, p}]} end)

    quote generated: true do
      case input do
        unquote(pattern) -> unquote(v)
        _ -> :missing
      end
    end
  end

  defp clauses(%{"rules" => rules}, env) do
    branch(for(r <- rules, do: {guard(r["when"], env), Macro.escape(answer(r))}), :abstain)
  end

  defp clauses(%{"tree" => node}, env), do: clauses(node, env)

  defp clauses(%{"if" => c} = n, env),
    do: branch([{guard(c, env), clauses(n["then"], env)}], clauses(n["else"], env))

  defp clauses(n, _env), do: Macro.escape(answer(n))

  defp branch(guarded, otherwise) do
    arms = for {guard, result} <- guarded, do: {:->, [generated: true], [[{:when, [], [{:_, [], nil}, guard]}], result]}
    last = {:->, [generated: true], [[{:_, [], nil}], otherwise]}
    {:case, [generated: true], [[], [do: arms ++ [last]]]}
  end

  defp guard(%{"all" => cs}, env), do: join(cs, env, true, :and)
  defp guard(%{"any" => cs}, env), do: join(cs, env, false, :or)
  defp guard(%{"not" => c}, env), do: quote(generated: true, do: not unquote(guard(c, env)))
  defp guard(%{"matches" => _} = c, {_, found}), do: quote(generated: true, do: unquote(found[c]) == true)

  defp guard(%{"field" => path} = c, {vars, _}) do
    v = vars[path]
    [{op, value}] = c |> Map.delete("field") |> Map.to_list()
    x = Macro.escape(value)

    case op do
      "exists" when value -> quote(generated: true, do: unquote(v) != :missing)
      "exists" -> quote(generated: true, do: unquote(v) == :missing)
      "eq" -> quote(generated: true, do: unquote(v) != :missing and unquote(v) == unquote(x))
      "ne" -> quote(generated: true, do: unquote(v) != :missing and unquote(v) != unquote(x))
      "in" -> quote(generated: true, do: unquote(v) != :missing and unquote(v) in unquote(x))
      "gt" -> quote(generated: true, do: is_number(unquote(v)) and unquote(v) > unquote(x))
      "lt" -> quote(generated: true, do: is_number(unquote(v)) and unquote(v) < unquote(x))
    end
  end

  defp join([], _env, empty, _op), do: empty

  defp join(cs, env, _empty, op) do
    cs |> Enum.map(&guard(&1, env)) |> Enum.reduce(fn g, acc -> {op, [generated: true, import: Kernel], [acc, g]} end)
  end
end
