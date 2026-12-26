defmodule Cascode.System2.Think do
  @moduledoc """
  How many tokens a model may think before a reply, by the kind of step (`:think_tokens` of `Cascode.Tier.System2`).

  `reasoning_effort` is for a whole conversation: some templates (Qwen4's) say it at the start of the prompt, so another word for one step
  has the model server read everything again. A limit is not in the prompt, so each step, and a sub-agent that works in place, may have its own.

  It is one number for every step, or a map (or a keyword list) with any of

  - `first`: the first call of a run;
  - `tools`: each call after it, which has what the tools returned;
  - `last`: the last call that `:steps` allows, which has to answer. It is only this, also when it is the first.

  0 is no thinking. A step that is not named has no limit. The tokens are part of the reply, so they count for `:tokens` as before.

  It is sent as `thinking_budget_tokens`, llama.cpp's name for it. Others have other names, and a provider may refuse a request with a field
  that it does not know. So it is sent only when each model the gateway could take from the request, `fallbacks` included, is named in
  `:think_models`: by its whole name, or by its provider, which is what comes before its first `/`. Bifrost drops such a field unless the header
  `x-bf-passthrough-extra-params` says otherwise, which goes with it, and with no request that has no limit. With it Bifrost also passes on
  other fields of `:request` that it does not know.
  """
  alias Cascode.System2.Recipes

  @field "thinking_budget_tokens"
  @kinds ~w(first tools last)

  @doc "What is wrong with a limit, in words, or `nil`."
  def wrong(nil), do: nil
  def wrong(n) when is_integer(n) and n >= 0, do: nil

  def wrong(limit) do
    steps = steps(limit)

    if steps == %{} or Map.keys(steps) -- @kinds != [] or
         not Enum.all?(Map.values(steps), &(is_integer(&1) and &1 >= 0)),
       do: "a whole number, 0 for none, or such numbers for any of #{Enum.join(@kinds, ", ")}"
  end

  @doc "Raises when a run's limit is wrong, or when no model is said to take one."
  def check!(opts) do
    models = opts.think_models

    (is_list(models) and Enum.all?(models, &is_binary/1)) ||
      raise ArgumentError, ":think_models is a list of models or providers"

    recipes = for {_, %{"think_tokens" => limit}} <- (opts.recipes || %{})["classes"] || %{}, do: limit
    limits = Enum.reject([opts.think_tokens | recipes], &is_nil/1)
    for limit <- limits, why = wrong(limit), do: raise(ArgumentError, ":think_tokens is " <> why)

    if limits != [] and models == [],
      do: raise(ArgumentError, ":think_tokens needs :think_models, the models that take such a limit")
  end

  @doc "The request with the limit of this step, or as it was. `turn` counts from 1, and `left` is how many are left with this one."
  def put(request, opts, turn, left) do
    limit = limit(opts.think_tokens, if(left == 1, do: "last", else: if(turn == 1, do: "first", else: "tools")))
    models = [request["model"] | List.wrap(request["fallbacks"])]
    if limit && Enum.all?(models, &takes?(&1, opts.think_models)), do: Map.put(request, @field, limit), else: request
  end

  @doc "The header that goes with a request that has a limit."
  def headers(request, %{think_tokens: limit}) when limit != nil and is_map_key(request, @field),
    do: [{"x-bf-passthrough-extra-params", "true"}]

  def headers(_, _), do: []

  defp limit(limit, _) when is_integer(limit) or limit == nil, do: limit
  defp limit(limit, kind), do: steps(limit)[kind]

  defp takes?(model, models), do: model in models or Recipes.local?(model, models)

  defp steps(limit) when is_map(limit) and not is_struct(limit), do: Map.new(limit, fn {k, v} -> {to_string(k), v} end)
  defp steps([_ | _] = limit), do: if(Keyword.keyword?(limit), do: limit |> Map.new() |> steps(), else: %{})
  defp steps(_), do: %{}
end
