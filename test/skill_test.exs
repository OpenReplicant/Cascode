defmodule Cascode.SkillTest do
  use ExUnit.Case, async: true
  import ExUnit.CaptureLog

  alias Cascode.{FastPath, Skill, Triggers}
  alias Cascode.Tier.Skills

  @moduletag :tmp_dir
  @order_desk "test/fixtures/skills/order-desk"

  setup %{tmp_dir: tmp} do
    dir = Path.join(tmp, "order-desk")
    File.cp_r!(@order_desk, dir)
    {:ok, dir: dir}
  end

  defp order(goal \\ "Ship order H-856 with the fastest carrier.") do
    {:ok, skill} = Skill.load(@order_desk)
    Map.put(hd(Skill.cases(skill))["input"], "goal", goal)
  end

  test "the shipped skill is fresh, and its triggers and tree decide every case as expected" do
    {:ok, skill} = Skill.load(@order_desk)
    assert skill.stale == []
    assert {:ok, ^skill} = Skill.live(skill)
    {:ok, tier} = Skills.init([dirs: [@order_desk]], [])
    cases = Skill.cases(skill)
    assert length(cases) == 249

    for %{"id" => id, "input" => input, "expect" => expect} <- cases do
      case Skills.decide(input, tier) do
        :abstain -> assert expect == [], id
        {:answer, action, 0.95, _} -> assert action in expect, id
      end
    end
  end

  test "a stale skill refuses to run live, and the loop passes its inputs on", %{dir: dir, tmp_dir: tmp} do
    changes = [
      {"SKILL.md", "SKILL.md has changed"},
      {"system1/fast_path.json", "fast_path.json is not the file the manifest lists"},
      {"system1/evals/cases.jsonl", "evals/cases.jsonl is not the file the manifest lists"},
      {"system1/.extra", ".extra is not in the manifest"}
    ]

    for {file, reason} <- changes do
      path = Path.join(dir, file)
      before = File.read(path)
      File.write!(path, "\n", [:append])
      {:ok, skill} = Skill.load(dir)
      assert {:error, {:stale, reasons}} = Skill.live(skill)
      assert reason in reasons

      log =
        capture_log(fn ->
          {:ok, loop} = Cascode.new(ledger_path: Path.join(tmp, "l.jsonl"), tiers: [{Skills, dirs: [dir]}])
          assert {%{"tier" => "abstain", "action" => nil}, loop} = Cascode.decide(loop, order())
          Cascode.close(loop)
        end)

      assert log =~ "is stale and will not run"
      with {:ok, bytes} <- before, do: File.write!(path, bytes), else: (_ -> File.rm!(path))
    end

    File.rm!(Path.join(dir, "system1/evals/cases.jsonl"))
    {:ok, skill} = Skill.load(dir)
    assert skill.stale == ["evals/cases.jsonl is missing"]
    :ok = Skill.pin(dir)
    assert {:ok, %{stale: []}} = Skill.load(dir)
  end

  test "a file made from an earlier SKILL.md is stale though both hashes match", %{dir: dir} do
    old = Path.join(dir, "system1/manifest.json") |> File.read!() |> Cascode.JSON.decode!()
    File.write!(Path.join(dir, "SKILL.md"), "\nA new rule.\n", [:append])
    :ok = Skill.pin(dir)
    new = Path.join(dir, "system1/manifest.json") |> File.read!() |> Cascode.JSON.decode!()
    mixed = put_in(new["files"]["fast_path.json"], old["files"]["fast_path.json"])
    File.write!(Path.join(dir, "system1/manifest.json"), Cascode.JSON.encode!(mixed))
    assert {:ok, %{stale: ["fast_path.json was made from another SKILL.md"]}} = Skill.load(dir)
  end

  test "line endings in SKILL.md and a deployment's own records do not make a skill stale", %{dir: dir} do
    md = Path.join(dir, "SKILL.md")
    File.write!(md, md |> File.read!() |> String.replace("\n", "\r\n"))
    File.write!(Path.join(dir, "system1/ledger.jsonl"), "{}\n")
    assert {:ok, %{stale: []}} = Skill.load(dir)
  end

  test "what is not a v0.2 skill does not load", %{dir: dir, tmp_dir: tmp} do
    s1 = Path.join(dir, "system1")
    assert {:error, e} = Skill.load(tmp)
    assert e =~ "SKILL.md"

    File.rename!(Path.join(s1, "triggers.json"), Path.join(tmp, "t"))
    assert {:error, e} = Skill.load(dir)
    assert e =~ "needs triggers.json"
    File.rename!(Path.join(tmp, "t"), Path.join(s1, "triggers.json"))

    File.write!(Path.join(s1, "fast_path.json"), ~s|{"tree": {"action": "x", "run": "System.halt()"}}|)
    assert {:error, e} = Skill.load(dir)
    assert e =~ "an answer is an action and a confidence"

    File.write!(Path.join(s1, "manifest.json"), ~s({"spec": "0-draft"}))
    assert {:error, e} = Skill.load(dir)
    assert e =~ "0.2"

    other = Path.join(tmp, "other")
    File.cp_r!(@order_desk, other)
    assert {:error, e} = Skill.load(other)
    assert e =~ "name is the folder's"
    assert capture_log(fn -> assert {:ok, _} = Skills.init([dirs: [other]], []) end) =~ "will not run"
  end

  test "an answer's ledger entry names the skill and its version", %{tmp_dir: tmp} do
    path = Path.join(tmp, "ledger.jsonl")
    {:ok, loop} = Cascode.new(ledger_path: path, tiers: [{Skills, dirs: [@order_desk]}])
    {decision, loop} = Cascode.decide(loop, order())
    {:ok, skill} = Skill.load(@order_desk)
    assert %{"tier" => "skills", "action" => "pick_item", "confidence" => 0.95} = decision
    assert decision["by"] == %{"skill" => "order-desk", "sha256" => skill.sha256}
    assert {%{"tier" => "abstain"}, loop} = Cascode.decide(loop, order("Issue a refund for order H-856."))
    Cascode.close(loop)
    assert hd(Cascode.Ledger.read(path))["entry"]["by"] == decision["by"]
    assert {:ok, 2} = Cascode.Ledger.verify(path)
  end

  test "the index finds the skill that applies, by priority, and names a conflict" do
    on = fn v -> %{"on" => %{"field" => "env", "in" => v}} end

    index =
      Triggers.index([
        {"desk", Map.merge(on.(["desk"]), %{"priority" => 5, "unless" => [%{"field" => "hold", "eq" => true}]})},
        {"late", Map.merge(on.(["desk", "shop"]), %{"priority" => 9, "when" => %{"field" => "days", "gt" => 3}})},
        {"same", Map.put(on.(["desk"]), "priority", 5)},
        {"voice", %{"on" => %{"field" => "channel.kind", "in" => ["voice"]}}}
      ])

    assert Triggers.match(index, %{"env" => "desk", "days" => 4}) == {:ok, "late"}
    assert Triggers.match(index, %{"env" => "desk"}) == {:conflict, ["desk", "same"]}
    assert Triggers.match(index, %{"env" => "desk", "hold" => true}) == {:ok, "same"}
    assert Triggers.match(index, %{"env" => "shop"}) == :none
    assert Triggers.match(index, %{"channel" => %{"kind" => "voice"}}) == {:ok, "voice"}
    assert Triggers.match(index, %{}) == :none
    assert Triggers.match(Triggers.index([]), %{"env" => "desk"}) == :none
    assert_raise ArgumentError, fn -> Triggers.index([{"x", %{"when" => %{"field" => "a", "exists" => true}}}]) end
  end

  test "the starter skills load; they have no System 1 side, so the tier passes over them" do
    dirs = Path.wildcard("priv/skills/*")
    assert Enum.map(dirs, &Path.basename/1) == ~w(brief note plan-then-check propose-capability recall report)
    for dir <- dirs, do: assert({:ok, %{fast_path: nil, stale: []}} = Skill.load(dir))
    {:ok, tier} = Skills.init([dirs: dirs], [])
    assert Skills.decide(order(), tier) == :abstain
  end

  test "the compiled tree decides exactly like the interpreted one on every case" do
    {:ok, skill} = Skill.load(@order_desk)
    compiled = FastPath.compile(skill.fast_path)

    for %{"id" => id, "input" => input} <- Skill.cases(skill),
        do: assert(FastPath.decide(compiled, input) == FastPath.interpret(skill.fast_path, input), id)
  end
end
