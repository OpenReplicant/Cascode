defmodule Cascode.System2.Tools do
  @moduledoc """
  System 2's tools: a small advertised starter set, and `find_tools` for everything else.

  Small models do best with a short list, so only the starter set is advertised. Any other tool (the coding
  agent's, MCP servers', Cascode's own) is in the catalog, two steps away: `find_tools` searches it by what a tool
  does and returns up to three matches, each with its exact name and one example call. A call to a tool that is
  not loaded gets `not_loaded/2`'s message, which names `find_tools` and a query to try, so a guessed name costs
  one turn and teaches the step. Running the tools is the backend's job (build step 5).
  """

  @type tool :: %{name: String.t(), description: String.t(), example: map}

  @doc "The advertised starter set."
  @spec starter() :: [tool]
  def starter do
    [
      tool("recall", "Read from memory: find notes, past messages and facts about a topic.", %{
        "query" => "goals for this week"
      }),
      tool("note", "Write to memory: keep a fact or decision for later.", %{"text" => "Pete prefers short replies"}),
      tool("read", "Read a file in the workspace, read-only.", %{"path" => "README.md"}),
      tool("delegate", "Start a sub-agent with a brief and a recipe, and get its report back.", %{
        "brief" => "summarise the open pull requests",
        "recipe" => "research"
      }),
      tool("ledger", "Look up past decisions and their outcomes in the ledger.", %{"query" => "triage refunds"}),
      tool("file_gap", "File a capability gap: work no skill, tool or recipe covers.", %{
        "gap" => "cannot read PDFs"
      }),
      tool("find_tools", "Search every other tool by what it does; loads up to three matches for the next turn.", %{
        "query" => "run the tests"
      })
    ]
  end

  @doc "Builds a tool entry."
  def tool(name, description, example), do: %{name: name, description: description, example: example}

  @doc """
  Searches `catalog` for `query`: tools ranked by how many of the query's words appear in their name and
  description, ties by name; those with no word in common are left out. At most `limit` (3).
  """
  @spec find([tool], String.t(), pos_integer) :: [tool]
  def find(catalog, query, limit \\ 3) do
    words = words(query)

    catalog
    |> Enum.map(fn t -> {MapSet.size(MapSet.intersection(words, words(t.name <> " " <> t.description))), t} end)
    |> Enum.filter(fn {score, _} -> score > 0 end)
    |> Enum.sort_by(fn {score, t} -> {-score, t.name} end)
    |> Enum.take(limit)
    |> Enum.map(fn {_, t} -> t end)
  end

  @doc "The answer to a call of a tool that is not loaded."
  def not_loaded(name, query \\ nil) do
    q = query || name |> String.replace(["_", "-"], " ")
    "No tool named #{name} is loaded. Call find_tools with {\"query\": \"#{q}\"} and use a name it returns."
  end

  defp words(text) do
    text
    |> String.downcase()
    |> String.split(~r/[^a-z0-9]+/, trim: true)
    |> Enum.reject(&(&1 in ~w(a an the and or of to for in on by it its)))
    |> MapSet.new()
  end
end
