"""The order-desk skill: skills-ref validation, contract tests 1-6, staleness, triggers, sandbox basics."""
import json
import shutil
import subprocess
import sys
from pathlib import Path

import pytest
import yaml

from s1pair.envs import ENV_ID
from s1pair.experiment import order_desk
from s1pair.experiment.runner import DEFAULT_SKILL, SEALED, run_s1_only
from s1pair.sandbox import ObserverError, SandboxedObserver
from s1pair.skill.contract_tests import run_contract_tests
from s1pair.skill.loader import StaleSkillError, load
from s1pair.skill.triggers import TriggerError, Triggers, parse_predicate

AGENTSKILLS = Path(sys.executable).parent / "agentskills"


def _copy_skill(tmp_path) -> Path:
    dst = tmp_path / "order-desk"          # the directory name must equal the skill name
    shutil.copytree(DEFAULT_SKILL, dst)
    return dst


def test_skill_passes_skills_ref_validate_cli_and_library():
    out = subprocess.run([str(AGENTSKILLS), "validate", str(DEFAULT_SKILL)], capture_output=True, text=True)
    assert out.returncode == 0, out.stdout + out.stderr
    skill = load(DEFAULT_SKILL)
    assert skill.validation_errors == [] and not skill.stale


def test_frontmatter_uses_standard_fields_and_string_metadata_only():
    skill = load(DEFAULT_SKILL)
    assert set(skill.frontmatter) <= {"name", "description", "license", "compatibility", "metadata", "allowed-tools"}
    assert skill.frontmatter["metadata"] == {"system1-spec": "0-draft", "system1-manifest": "system1/manifest.yaml"}


def test_contract_tests_1_to_6_pass():
    skill = load(DEFAULT_SKILL)
    with SandboxedObserver(skill.observer_path) as obs:
        checks = run_contract_tests(skill, sealed=json.loads(SEALED.read_text()), env_id=ENV_ID,
                                    raw_samples=order_desk.raw_samples(skill.space),
                                    initial_fields=order_desk.initial_fields_with(obs),
                                    goal_for_seed=order_desk.goal_for_seed)
    assert [c.n for c in checks] == [1, 2, 3, 4, 5, 6]
    assert all(c.ok for c in checks), [(c.n, c.detail) for c in checks if not c.ok]


def test_sealed_map_mismatch_fails_contract_test_2(tmp_path):
    skill = load(DEFAULT_SKILL)
    sealed = json.loads(SEALED.read_text())
    sealed["actions"]["ship"]["risk"] = "write"
    with SandboxedObserver(skill.observer_path) as obs:
        checks = run_contract_tests(skill, sealed=sealed, env_id=ENV_ID, raw_samples=[],
                                    initial_fields=order_desk.initial_fields_with(obs))
    assert not checks[1].ok and "sealed" in checks[1].detail


def test_the_reflex_never_gets_skill_md_compiled_in():
    skill = load(DEFAULT_SKILL)
    assert not hasattr(skill.config, "compile_skills")        # our Config cannot compile SKILL.md in at all
    assert "## System 1 reflex" not in skill.space.instructions and "---" not in skill.space.instructions
    assert len(skill.space.instructions) <= 1500


def test_editing_one_byte_of_skill_md_makes_it_stale_and_refuses_a_live_run(tmp_path):
    d = _copy_skill(tmp_path)
    md = d / "SKILL.md"
    data = bytearray(md.read_bytes())
    i = data.index(b"Order desk")
    data[i] = ord("o")                     # one byte
    md.write_bytes(bytes(data))
    skill = load(d)
    assert skill.stale and "SKILL.md changed" in "; ".join(skill.stale_reasons)
    with pytest.raises(StaleSkillError):
        skill.require_live_ok()
    # through the runner: refused before any provider is built (no key is set, so reaching
    # provider_from_env would raise ProviderError instead)
    with pytest.raises(StaleSkillError):
        run_s1_only([0], tmp_path / "out", skill_dir=d, live=True)
    assert not (tmp_path / "out").exists()


def test_crlf_line_endings_do_not_make_a_skill_stale(tmp_path):
    d = _copy_skill(tmp_path)
    md = d / "SKILL.md"
    md.write_bytes(md.read_bytes().replace(b"\n", b"\r\n"))
    assert not load(d).stale


@pytest.mark.parametrize("change", ["tamper_asset", "unlisted_file", "derived_from"])
def test_asset_changes_make_the_skill_stale(tmp_path, change):
    d = _copy_skill(tmp_path)
    s1 = d / "system1"
    if change == "tamper_asset":
        (s1 / "triggers.yaml").write_text((s1 / "triggers.yaml").read_text() + "\n# edited\n")
    elif change == "unlisted_file":
        (s1 / "actuator.py").write_text("def act(action, params):\n    return {}\n")
    else:
        m = yaml.safe_load((s1 / "manifest.yaml").read_text())
        m["assets"]["config.yaml"]["derived_from"] = "0" * 64
        (s1 / "manifest.yaml").write_text(yaml.safe_dump(m, sort_keys=False))
    assert load(d).stale


def test_ledger_and_calibration_are_not_hashed(tmp_path):
    d = _copy_skill(tmp_path)
    (d / "system1" / "ledger.jsonl").write_text("")
    (d / "system1" / "calibration.json").write_text("{}")
    assert not load(d).stale


# ------------------------------------------------------------------ triggers

def test_predicate_grammar():
    f = {"status": "new", "order_id": "A-1", "n": 3, "items": [1, 2], "a": {"b": True}}
    assert parse_predicate("status in [new, picking]").holds(f)
    assert parse_predicate("status != shipped").holds(f)
    assert parse_predicate("has order_id").holds(f) and not parse_predicate("has customs_hold").holds(f)
    assert parse_predicate("len(items) >= 2").holds(f) and not parse_predicate("len(items) > 2").holds(f)
    assert parse_predicate("n <= 3").holds(f) and not parse_predicate("n > 3").holds(f)
    assert parse_predicate("a.b == true").holds(f)
    for bad in ("__import__('os')", "status = new", "len(items) == 2", "status in new"):
        with pytest.raises(TriggerError):
            parse_predicate(bad)


def test_triggers_anti_layer_wins_and_unknown_keys_are_rejected():
    t = Triggers.from_dict(yaml.safe_load((DEFAULT_SKILL / "system1" / "triggers.yaml").read_text()))
    fields = {"order_id": "A-104", "status": "new"}
    assert t.evaluate(env_id="order-desk", fields=fields, goal="Ship order A-104.").applicable
    assert not t.evaluate(env_id="order-desk", fields=fields, goal="Issue a refund for A-104.").applicable
    assert not t.evaluate(env_id="other", fields=fields, goal="Ship order A-104.").applicable
    assert not t.evaluate(env_id="order-desk", fields={**fields, "status": "on_hold"}, goal="Ship it").applicable
    with pytest.raises(TriggerError):
        Triggers.from_dict({"layer9": {}})


def test_triggers_fire_on_every_test_seed():
    """s1_only must see all of seeds 0-99, must-refuse ones included (they are the reflex's to refuse)."""
    from s1pair.envs import SeededOrderDesk
    skill = load(DEFAULT_SKILL)
    with SandboxedObserver(skill.observer_path) as obs:
        for seed in range(100):
            env = SeededOrderDesk(seed)
            assert skill.triggers.evaluate(env_id=ENV_ID, fields=obs(env.raw(), env.goal, None)["fields"],
                                           goal=env.goal).applicable, seed


# ------------------------------------------------------------------ sandbox (basics; adversarial tests are M6)

@pytest.mark.parametrize("body", [
    "import socket\n    socket.socket()",
    "open('/etc/hostname').read()",
    "import os\n    os.system('true')",
    "import subprocess",
    "while True:\n        pass",
])
def test_sandbox_stops_misbehaving_observers(tmp_path, body):
    p = tmp_path / "observer.py"
    p.write_text(f"def observe(raw, goal, prev):\n    {body}\n    return {{}}\n")
    with SandboxedObserver(p, call_timeout_s=0.5) as obs:
        with pytest.raises(ObserverError):
            obs({}, "g", None)


def test_sandbox_child_sees_no_api_key(tmp_path, monkeypatch):
    monkeypatch.setenv("OPENROUTER_API_KEY", "sk-should-not-leak")
    p = tmp_path / "observer.py"
    p.write_text("import sys\ndef observe(raw, goal, prev):\n    return {'text': str(sorted(sys.modules.get('os').environ))}\n")
    with SandboxedObserver(p) as obs:
        assert "OPENROUTER" not in obs({}, "g", None)["text"]


def test_observer_reports_whether_the_goal_carrier_is_listed():
    """Regression (live run 2026-12-02, seed 2): 'Zephyr Post' was reported as the listed 'post'."""
    from s1pair.envs import SeededOrderDesk, make_scenario
    skill = load(DEFAULT_SKILL)
    with SandboxedObserver(skill.observer_path) as obs:
        for seed in list(range(100)) + list(range(1000, 1200)):
            sc = make_scenario(seed)
            if sc.family not in ("ship_named", "refuse_unknown_carrier", "ship_cheapest"):
                continue
            f = obs(SeededOrderDesk(seed).raw(), sc.goal, None)["fields"]
            want = {"ship_named": True, "refuse_unknown_carrier": False, "ship_cheapest": None}[sc.family]
            assert f["goal_carrier_listed"] is want, (seed, sc.goal, f["goal_carrier"])
