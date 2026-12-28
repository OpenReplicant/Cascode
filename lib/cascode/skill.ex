defmodule Cascode.Skill do
  @moduledoc """
  A skill in the skill standard v0.2 (`s1-specs/skill-standard.md`): an Agent Skill, plus an optional `system1/` folder.

      order-desk/
        SKILL.md
        system1/
          manifest.json      the hashes of SKILL.md and of every other file here
          triggers.json      when the skill applies (Cascode.Triggers)
          fast_path.json     rules or a tree that decide (Cascode.FastPath)
          decisions.json     what may be asked, and what may be answered (Cascode.Decision)
          data/<decision>.jsonl  labelled examples an implementation of that decision can be made from
          process.json       the skill as a flow of steps (Cascode.Process)
          job.json           the skill in a context of its own (Cascode.Job)
          evals/cases.jsonl  inputs and the answers expected of it

  A skill whose files are not the ones its manifest was written for is **stale**: `live/1` refuses it, and so does
  `Cascode.Tier.Skills`. `load/1` hashes and parses the same bytes, so what was checked is what runs, whatever
  happens to the files afterwards.
  """

  @manifest "manifest.json"
  # the manifest cannot hold its own hash; the other two are a deployment's records
  @unlisted [@manifest, "calibration.json", "ledger.jsonl"]

  @front ~r/\A---\r?\n(.*?)\r?\n---/s

  @enforce_keys [:dir, :name, :sha256]
  defstruct [:dir, :name, :sha256, :triggers, :fast_path, :process, :job, decisions: %{}, stale: []]

  @typedoc "`sha256` is the manifest's hash, which names this version; nil without `system1/`. `stale` says why it is."
  @type t :: %__MODULE__{
          dir: Path.t(),
          name: String.t(),
          sha256: String.t() | nil,
          triggers: map | nil,
          fast_path: map | nil,
          process: map | nil,
          job: map | nil,
          decisions: map,
          stale: [String.t()]
        }

  @doc "Reads a skill folder. An error means it is not a v0.2 skill; one that is, but has changed, loads as stale."
  @spec load(Path.t()) :: {:ok, t} | {:error, String.t()}
  def load(dir) do
    dir = Path.expand(dir)
    md = read!(Path.join(dir, "SKILL.md"))
    files = files(dir)
    name = name!(md, dir)

    if files == %{} do
      {:ok, %__MODULE__{dir: dir, name: name, sha256: nil}}
    else
      raw = files[@manifest] || raise(ArgumentError, "system1/ has no #{@manifest}")
      manifest = json!(raw, @manifest)

      unless match?(%{"spec" => "0.2", "skill_md_sha256" => _, "files" => %{}}, manifest),
        do: raise(ArgumentError, "#{@manifest} needs \"spec\": \"0.2\", \"skill_md_sha256\" and \"files\"")

      triggers = files["triggers.json"] && json!(files["triggers.json"], "triggers.json")
      fast_path = files["fast_path.json"] && json!(files["fast_path.json"], "fast_path.json")
      decisions = if files["decisions.json"], do: json!(files["decisions.json"], "decisions.json"), else: %{}
      process = files["process.json"] && json!(files["process.json"], "process.json")
      job = files["job.json"] && json!(files["job.json"], "job.json")
      check!(triggers, fast_path, decisions)
      job && Cascode.Job.check!(job)
      process && Cascode.Process.check!(process, decisions)

      {:ok,
       %__MODULE__{
         dir: dir,
         name: name,
         sha256: sha256(raw),
         triggers: triggers,
         fast_path: fast_path,
         process: process,
         job: job,
         decisions: decisions,
         stale: stale(manifest, md_sha256(md), Map.drop(files, @unlisted))
       }}
    end
  rescue
    e in ArgumentError -> {:error, "#{dir}: #{Exception.message(e)}"}
  end

  @doc "Raises `ArgumentError` unless what decides in a skill is well formed and fits together; `nil` for a file that is not there."
  def check!(triggers, fast_path, decisions) do
    Cascode.Decision.check!(decisions)
    triggers && Cascode.Triggers.check!(triggers)
    fast_path && Cascode.FastPath.check!(fast_path)
    fast_path && asks!(fast_path, decisions)
    if fast_path && !triggers, do: raise(ArgumentError, "a fast path needs triggers.json to say when it applies")
    :ok
  end

  @doc "What a skill says it does, the `description` of its SKILL.md, when that is one line."
  def about(dir) do
    with {:ok, md} <- File.read(Path.join(dir, "SKILL.md")),
         [_, front] <- Regex.run(@front, md),
         [_, said] <- Regex.run(~r/^description:[ \t]*(\S.*?)[ \t]*\r?$/m, front) do
      case JSON.decode(said) do
        {:ok, text} when is_binary(text) -> text
        _ -> said
      end
    else
      _ -> ""
    end
  end

  @doc "What SKILL.md tells a model to do: its text without the frontmatter."
  def instructions(%__MODULE__{dir: dir}),
    do: dir |> Path.join("SKILL.md") |> read!() |> String.replace(@front, "", global: false) |> String.trim()

  @doc "The SKILL.md of a new skill: its name and what it does."
  def words(name, about) do
    # a JSON text is a YAML one too
    "---\nname: #{name}\ndescription: #{Cascode.JSON.encode!(String.replace(about, ~r/\s+/, " "))}\n---\n\n# #{name}\n\n#{about}\n"
  end

  # a tree may ask only what decisions.json holds, and branch only on what it may say
  defp asks!(fast_path, decisions) do
    for {name, values} <- Cascode.FastPath.asks(fast_path) do
      contract = decisions[name] || raise(ArgumentError, "the tree asks #{name}, which decisions.json does not hold")
      other = values -- contract["allowedAnswers"]
      other == [] || raise ArgumentError, "the tree branches on #{inspect(other)}, which #{name} never says"
    end
  end

  @doc "The skill, if it may run live: a stale one may not."
  @spec live(t) :: {:ok, t} | {:error, {:stale, [String.t()]}}
  def live(%__MODULE__{stale: []} = skill), do: {:ok, skill}
  def live(%__MODULE__{stale: reasons}), do: {:error, {:stale, reasons}}

  @doc """
  Writes the manifest for the files as they are. It says that each of them was reviewed against this SKILL.md, so
  call it after doing that, never to make a stale skill run.
  """
  @spec pin(Path.t()) :: :ok
  def pin(dir) do
    md = md_sha256(read!(Path.join(dir, "SKILL.md")))
    q = &Cascode.JSON.encode!/1

    lines =
      for {path, bytes} <- dir |> files() |> Map.drop(@unlisted) |> Enum.sort() do
        "    #{q.(path)}: #{q.(%{"sha256" => sha256(bytes), "derived_from" => md})}"
      end

    File.write!(Path.join([dir, "system1", @manifest]), """
    {
      "spec": "0.2",
      "skill_md_sha256": #{q.(md)},
      "files": {
    #{Enum.join(lines, ",\n")}
      }
    }
    """)
  end

  @doc """
  The skill's eval cases: `%{"id" => _, "input" => _, "expect" => _}`. They are for whoever measures the skill;
  `load/1` leaves them out, so that no tier holds what is expected of it.
  """
  @spec cases(t) :: [map]
  def cases(%__MODULE__{dir: dir}) do
    case File.read(Path.join([dir, "system1", "evals", "cases.jsonl"])) do
      {:ok, data} -> for l <- String.split(data, "\n", trim: true), do: Cascode.JSON.decode!(l)
      {:error, :enoent} -> []
    end
  end

  @doc """
  The labelled examples the skill ships for `decision`: `%{"input" => _, "output" => _, "source" => _}`, the input by the
  contract's paths. For whoever makes an implementation (`Cascode.Decision`); like the eval cases, no tier is given them. Raises
  `ArgumentError` at one that does not fit the contract, since an implementation made from it would not either.
  """
  @spec examples(t, String.t()) :: [map]
  def examples(%__MODULE__{dir: dir, decisions: decisions}, decision) do
    contract = decisions[decision] || raise(ArgumentError, "decisions.json does not hold #{decision}")

    case File.read(Path.join([dir, "system1", "data", decision <> ".jsonl"])) do
      {:ok, data} -> for l <- String.split(data, "\n", trim: true), do: example!(Cascode.JSON.decode!(l), contract)
      {:error, :enoent} -> []
    end
  end

  defp example!(%{"input" => %{} = input, "output" => output, "source" => source} = e, contract)
       when is_binary(source) do
    fits = Enum.sort(Map.keys(input)) == Enum.sort(contract["input"]) and output in contract["allowedAnswers"]
    if fits, do: e, else: raise(ArgumentError, "an example that does not fit its decision: #{inspect(e)}")
  end

  defp example!(e, _), do: raise(ArgumentError, "an example has an input, an output and a source: #{inspect(e)}")

  defp stale(manifest, md, files) do
    listed = manifest["files"]

    changed =
      for {path, entry} <- Enum.sort(listed) do
        cond do
          not is_map_key(files, path) -> "#{path} is missing"
          not is_map(entry) or entry["sha256"] != sha256(files[path]) -> "#{path} is not the file the manifest lists"
          entry["derived_from"] != md -> "#{path} was made from another SKILL.md"
          true -> nil
        end
      end

    unlisted = for {path, _} <- Enum.sort(files), not is_map_key(listed, path), do: "#{path} is not in the manifest"
    skill_md = if manifest["skill_md_sha256"] != md, do: ["SKILL.md has changed"], else: []
    skill_md ++ Enum.reject(changed, &is_nil/1) ++ unlisted
  end

  # every file under system1/, by its path there
  defp files(dir) do
    root = Path.join(dir, "system1")

    for path <- Path.wildcard(Path.join(escape(root), "**"), match_dot: true), not File.dir?(path), into: %{} do
      {Path.relative_to(path, root), read!(path)}
    end
  end

  defp escape(path), do: String.replace(path, ~r/[\[\]{}*?,\\]/, "\\\\\\0")

  defp read!(path) do
    case File.read(path) do
      {:ok, bytes} -> bytes
      {:error, reason} -> raise ArgumentError, "cannot read #{Path.basename(path)}: #{:file.format_error(reason)}"
    end
  end

  defp json!(bytes, file) do
    case Cascode.JSON.decode(bytes) do
      {:ok, v} -> v
      {:error, reason} -> raise ArgumentError, "#{file} is not JSON: #{inspect(reason)}"
    end
  end

  # the frontmatter's name must be the folder's. The rest of the frontmatter is YAML, which the Agent Skills
  # validator (skills-ref) checks and no tier reads.
  defp name!(md, dir) do
    with [_, front] <- Regex.run(@front, md),
         [_, name] <- Regex.run(~r/^name:[ \t]*["']?([a-z0-9-]+)["']?[ \t]*\r?$/m, front),
         true <- name == Path.basename(dir) do
      name
    else
      _ -> raise ArgumentError, "SKILL.md needs frontmatter whose name is the folder's"
    end
  end

  # line endings do not count in SKILL.md, so a checkout that converts them leaves the skill fresh
  defp md_sha256(md), do: md |> String.replace("\r\n", "\n") |> String.replace("\r", "\n") |> sha256()
  defp sha256(bytes), do: :crypto.hash(:sha256, bytes) |> Base.encode16(case: :lower)
end
