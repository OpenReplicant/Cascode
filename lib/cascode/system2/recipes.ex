defmodule Cascode.System2.Recipes do
  @moduledoc """
  Which model, tools and caps a task gets, by its class and the profile in force; and which models a private task may
  use.

  The table is data, written by whoever runs the loop: a JSON file, or the same as a map.

      {"local": ["local-llm"],
       "profile": "local only",
       "prices": {"nim/big": {"in": 0.5, "out": 1.5}},
       "classes": {
         "research": {"tools": ["recall", "find_tools", "use_tool"], "steps": 20,
                      "models": {"local only": "local-llm/small", "best quality": "nim/big"}}}}

  - `local`: the providers on this machine, a provider being a model's name up to its first `/`;
  - `profile`: the one in force, unless the option `:profile` names another. The names are the table's own, but for
    `local only`, which every class may name local models under, and nothing else;
  - `classes`: for each, `models` (one for each profile it can be done under) and any of `tools`, `steps`, `tokens`,
    `time`, `result_chars`, `remind_chars`, `exchange_chars`, `strays`, `request` and `think_tokens`, which take the place of the tier's options. A tool named there must have
    something behind it, or the tier does not start;
  - `prices`: dollars for a million tokens read and written. With one, a run's end says what it cost.

  A private task takes its class's `local only` recipe under every profile. That is only the choice; the refusal is
  `refuse/2`, which the run asks before each call to a model, whatever chose it.
  """

  alias Cascode.JSON

  @local_only "local only"
  @settings ~w(tools steps tokens time result_chars remind_chars exchange_chars strays request think_tokens)

  @doc "Reads and checks a table; raises when it is wrong."
  def load!(nil), do: nil
  def load!(path) when is_binary(path), do: path |> File.read!() |> JSON.decode!() |> load!()

  def load!(%{"local" => local, "classes" => classes} = table) when is_list(local) and is_map(classes) do
    for {class, recipe} <- classes do
      models = recipe["models"]
      (is_map(models) and models != %{}) || raise ArgumentError, "recipe #{class} names no models"
      unknown = Map.keys(recipe) -- ["about", "models" | @settings]
      unknown == [] || raise ArgumentError, "recipe #{class} has unknown settings: #{Enum.join(unknown, ", ")}"
      model = models[@local_only]

      if model != nil and not local?(model, local) do
        raise ArgumentError, "recipe #{class} is not local under #{@local_only}: #{model}"
      end
    end

    table
  end

  def load!(_), do: raise(ArgumentError, "a recipe table needs \"local\" and \"classes\"")

  @doc """
  Whether an input is private: yes, unless it says `"private" => false`, or says nothing and `unmarked` is `:open`.
  """
  def private?(input, unmarked), do: Map.get(input, "private", unmarked != :open) != false

  @doc "Puts the recipe for `class` into a run's options; without a class they stay as they are."
  def pick(%{recipes: table} = opts, class) when table != nil and class != nil do
    profile = if opts.private, do: @local_only, else: opts.profile

    case table["classes"][class] do
      nil ->
        {:error, "no recipe for the class #{inspect(class)}"}

      %{"models" => %{^profile => model}} = recipe ->
        settings = for {k, v} <- Map.take(recipe, @settings), into: %{}, do: {String.to_existing_atom(k), v}
        {:ok, opts |> Map.merge(settings) |> Map.merge(%{model: model, class: class})}

      _ ->
        {:error, "no #{profile} recipe for the class #{class}"}
    end
  end

  def pick(%{model: nil}, _class), do: {:error, "the task has no class, and no model is set for that"}
  def pick(opts, _class), do: {:ok, opts}

  @doc "Whether a run is held to local models: its task is private, or the profile in force is `local only`."
  def confined?(opts),
    do: opts.private or Map.get(opts, :keeps, false) or (opts.recipes != nil and opts.profile == @local_only)

  @doc "Why a chat request may not leave, or `nil`. It looks at every model the gateway could take from the request."
  def refuse(request, opts) do
    others = List.wrap(request["fallbacks"])
    outside = Enum.reject([request["model"] | others], &local?(&1, opts.local))

    if confined?(opts) and outside != [] do
      who =
        cond do
          opts.private -> "a private task"
          Map.get(opts, :keeps, false) -> "a run that may read private content"
          true -> "the profile #{@local_only}"
        end

      "#{who} may not use #{Enum.map_join(outside, ", ", &if(is_binary(&1), do: &1, else: inspect(&1)))}"
    end
  end

  @doc "What the tokens cost in dollars, or `nil` without a price."
  def cost(opts, read, written) do
    with %{"in" => a, "out" => b} <- get_in(opts.recipes || %{}, ["prices", opts.model]),
         do: (read * a + written * b) / 1_000_000,
         else: (_ -> nil)
  end

  @doc "Whether a model is of a local provider."
  def local?(model, local), do: is_binary(model) and hd(String.split(model, "/")) in local
end
