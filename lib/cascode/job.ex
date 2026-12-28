defmodule Cascode.Job do
  @moduledoc """
  A skill that runs in a context of its own, beside a talk: it gets only its input, and only its answer comes back.

  The skill has a `system1/job.json`:

      {"gather": {"tool": "search", "pages": 3},     what is fetched first, by one tool; the rest is for that tool
       "most": 160,                                  how many tokens the answer may have
       "begins": "looking it up now"}                what may be said while it runs

  `gather` may be left out. Its SKILL.md is the instructions, in which `{{name}}` is a fact that the caller gives. When it runs
  is in `triggers.json`, as for any skill (`Cascode.Triggers`).

  The model gets no tool. What was fetched is only text to it, and all it can do is write an answer; what comes of that is the
  caller's. An answer made from what a tool fetched is marked `"untrusted"`.
  """
  alias Cascode.{Skill, Slot}

  @doc "Raises `ArgumentError` unless `job` is well formed."
  def check!(%{"most" => most} = job) when is_integer(most) and most > 0 do
    ok =
      Map.keys(job) -- ["gather", "most", "begins"] == [] and is_binary(Map.get(job, "begins", "")) and
        (job["gather"] == nil or match?(%{"tool" => t} when is_binary(t), job["gather"]))

    if ok, do: :ok, else: raise(ArgumentError, "a job has gather (with a tool), most and begins: #{inspect(job)}")
  end

  def check!(job), do: raise(ArgumentError, "a job needs \"most\", a number of tokens: #{inspect(job)}")

  @doc """
  Runs it on `input`, whose `"text"` is what was asked. `tools` are `%{name => fun}`, `fun.(input, gather)` giving
  `{:ok, %{"text" => text, "from" => [address]}}` or `{:error, why}`. `facts` fill the instructions.
  """
  @spec run(Skill.t(), map, Slot.t(), map, map) :: {:ok, map} | {:error, term}
  def run(%Skill{job: %{} = job} = skill, input, slot, tools \\ %{}, facts \\ %{}) do
    with {:ok, got} <- gather(job["gather"], input, tools),
         text = Enum.reject([got["text"], input["text"]], &(&1 in [nil, ""])) |> Enum.map_join("\n\n", &Slot.plain/1),
         {:ok, answer} <- Slot.write(slot, fill(Skill.instructions(skill), facts), text, job["most"]) do
      {:ok, %{"answer" => answer, "from" => got["from"] || [], "untrusted" => job["gather"] != nil}}
    end
  end

  defp gather(nil, _, _), do: {:ok, %{}}

  defp gather(%{"tool" => name} = how, input, tools) do
    case tools[name] do
      nil -> {:error, "there is no tool #{name}"}
      tool -> tool.(input, how)
    end
  end

  defp fill(text, facts), do: Regex.replace(~r/\{\{(\w+)\}\}/, text, fn _, name -> to_string(facts[name] || "") end)
end
