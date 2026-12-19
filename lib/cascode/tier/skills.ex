defmodule Cascode.Tier.Skills do
  @moduledoc """
  Compiled skills: the skill whose triggers apply decides by its fast-path, or abstains.

      {Cascode.Tier.Skills, dirs: ["skills/order-desk"]}

  `init/2` loads the folders (`Cascode.Skill`) and compiles their triggers and fast-paths. A stale skill, or a folder
  that is not a v0.1 skill, is left out with a logged warning: its inputs go on to the next tier, and the other skills
  keep running. A skill with no fast-path has nothing to decide with and is passed over. When two skills apply at the
  same priority, neither decides.

  An answer names the skill and its version in the ledger: `"by" => %{"skill" => name, "sha256" => manifest hash}`.
  """
  @behaviour Cascode.Tier

  alias Cascode.{FastPath, Skill, Triggers}
  require Logger

  @impl true
  def init(opts, _taught) do
    skills = opts |> Keyword.fetch!(:dirs) |> Enum.flat_map(&live/1) |> Enum.filter(& &1.fast_path)
    names = Enum.map(skills, & &1.name)
    names == Enum.uniq(names) || raise ArgumentError, "two skills have one name: #{inspect(names -- Enum.uniq(names))}"

    {:ok,
     %{
       index: Triggers.index(for s <- skills, do: {s.name, s.triggers}),
       skills:
         Map.new(skills, &{&1.name, {FastPath.compile(&1.fast_path), %{"skill" => &1.name, "sha256" => &1.sha256}}})
     }}
  end

  @impl true
  def decide(input, %{index: index, skills: skills}) do
    with {:ok, name} <- Triggers.match(index, input),
         {fast_path, by} = Map.fetch!(skills, name),
         {:answer, action, confidence} <- FastPath.decide(fast_path, input) do
      {:answer, action, confidence, by}
    else
      _ -> :abstain
    end
  end

  defp live(dir) do
    with {:ok, skill} <- Skill.load(dir), {:ok, skill} <- Skill.live(skill) do
      [skill]
    else
      {:error, {:stale, reasons}} ->
        Logger.warning("skill #{dir} is stale and will not run: #{Enum.join(reasons, "; ")}")
        []

      {:error, reason} ->
        Logger.warning("skill will not run: #{reason}")
        []
    end
  end
end
