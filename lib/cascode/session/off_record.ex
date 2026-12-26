defmodule Cascode.Session.OffRecord do
  @moduledoc """
  The options of a session of which nothing is kept, made from those of the one it is started beside (`Cascode.Session.off_record/1`).

  What could keep something, or send it away, is taken out, and only what is known to read stays: a tool of the catalog may do anything,
  so none is left, and neither is a helper that runs elsewhere.
  `Cascode.System2.Guard` is no hook of the loop, and stays.
  """
  alias Cascode.System2.{Loop, Recipes}
  alias Cascode.Tier.System2

  @said "\n\nThis conversation is off the record. Nothing of it is kept, and you can write nothing down, look nothing up on the web and hand " <>
          "nothing to a program elsewhere, whatever is said above. If that is asked for, say so."

  @doc "The loop's options and the session's."
  def options(loop, opts) do
    tiers = for {System2, own} <- Keyword.get(loop, :tiers, []), do: {System2, system2(own)}
    tiers != [] || raise ArgumentError, "off the record there is only the model, and this session has none"

    {loop |> Keyword.merge(ledger_path: :memory, tiers: tiers) |> Keyword.delete(:hooks),
     opts
     |> Keyword.delete(:now)
     |> Keyword.update(:input, %{"private" => true}, &Map.put(&1, "private", true))}
  end

  defp system2(own) do
    own = if is_function(own, 0), do: own.(), else: own
    gone = names(own)
    own = agent(own, gone)
    recipes = own[:recipes] && own[:recipes] |> Recipes.load!() |> recipes(gone(gone, own))

    own
    |> Keyword.merge(labels: false, unmarked: :private)
    |> Keyword.drop([:remind_open, :profile])
    |> then(&if(recipes, do: Keyword.put(&1, :recipes, recipes), else: &1))
    |> then(&if(&1[:prompt], do: Keyword.update!(&1, :prompt, fn text -> text <> @said end), else: &1))
  end

  # the names of all that is taken out, of the agent and of its helpers, since their recipes are in one table
  defp names(own) do
    helpers = for {_, o} <- own[:delegates] || %{}, name <- names(o), do: name
    Enum.uniq(~w(note find_tools use_tool) ++ for(t <- own[:catalog] || [], do: to_string(t[:name])) ++ helpers)
  end

  defp gone(gone, own), do: if(own[:delegates] in [nil, %{}], do: ["delegate" | gone], else: gone)

  defp agent(own, gone) do
    helpers =
      for {name, o} <- own[:delegates] || %{}, here?(o), into: %{}, do: {name, agent(o, gone)}

    own = own |> Keyword.drop([:note, :now, :catalog]) |> Keyword.replace(:delegates, helpers)
    if own[:tools], do: Keyword.update!(own, :tools, &(&1 -- gone(gone, own))), else: own
  end

  # one that works in Cascode's own loop, and had nothing of the catalog, without which it would not do what it is for
  defp here?(own), do: match?({Loop, _}, own[:backend] || {Loop, []}) and own[:catalog] in [nil, []]

  defp recipes(%{"classes" => classes} = table, gone) do
    %{
      table
      | "classes" =>
          Map.new(classes, fn {class, r} ->
            {class, if(r["tools"], do: %{r | "tools" => r["tools"] -- gone}, else: r)}
          end)
    }
  end
end
