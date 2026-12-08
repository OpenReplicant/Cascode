"""The system1-skills standard (v0): our skills converted to it run exactly as before; pins catch edits; risk maps
both ways (s1-specs/modules.md Changes 2026-12-07, "read both")."""
import json
from pathlib import Path

import pytest
import yaml

from s1pair.cli import main
from s1pair.skill import standard
from s1pair.skill.loader import load

SKILLS = Path(__file__).resolve().parents[1] / "skills"


def _steps(run_dir: Path) -> dict:
    out = {}
    for p in sorted((run_dir / "traces").glob("*.json")):
        t = json.loads(p.read_text())
        out[p.name] = [(s["action"], s["params"], s["verdict"], s["state"]) for s in t["steps"]]
    return out


@pytest.mark.parametrize("name,seeds", [("order-desk", "0-29"), ("doclabel", "0-19")])
def test_a_converted_skill_runs_step_for_step_like_the_original(name, seeds, tmp_path):
    conv = standard.convert(SKILLS / name, tmp_path / "std" / name)
    skill = load(conv)
    assert skill.format == "system1-skills v0" and not skill.stale
    assert skill.space.actions.keys() == load(SKILLS / name).space.actions.keys()
    for skill_dir, out in ((SKILLS / name, "old"), (conv, "new")):
        assert main(["run", "--arm", "s1_only", "--skill", str(skill_dir), "--seeds", seeds, "--policy", "perfect",
                     "--out", str(tmp_path / out)]) == 0
    assert _steps(tmp_path / "new") == _steps(tmp_path / "old")
    assert json.loads((tmp_path / "new" / "summary.json").read_text())["contract_tests"]


def test_the_standard_core_is_what_its_tools_read(tmp_path):
    doc = yaml.safe_load((standard.convert(SKILLS / "order-desk", tmp_path / "od") / "system1.yaml").read_text())
    assert doc["system1"] == "v0" and doc["fallback"] == "model"
    assert doc["policies"]["ship"]["contract"]["effects"] == [{"tool": "ship", "risk": "irreversible"}]
    assert doc["policies"]["ship"]["when"] == {"observer": "next-action", "match": "ship", "min_confidence": 0.9}
    adapter = doc["observers"]["next-action"]["adapters"]["s1pair"]
    assert (tmp_path / "od" / adapter).is_file() and not adapter.endswith(".py")   # the reference runner defers


def test_an_edit_makes_the_skill_stale_until_pinned(tmp_path):
    d = standard.convert(SKILLS / "order-desk", tmp_path / "od")
    obs = d / "observers" / "state.py"
    obs.write_text(obs.read_text() + "\n# edited\n")
    assert any("state.py" in r for r in load(d).stale_reasons)
    assert main(["pin", str(d)]) == 0
    assert not load(d).stale


def test_risk_from_the_standard_never_lowers(tmp_path):
    doc = {"system1": "v0", "name": "x", "version": "0.1.0", "fallback": "model", "observers": {},
           "policies": {"refund": {"when": {"observer": "q", "match": "refund"}, "do": "scripts/act.py",
                                   "status": "active", "contract": {"effects": [{"tool": "lookup", "risk": "read"},
                                                                                {"tool": "pay", "risk": "irreversible"}]}},
                        "notify": {"when": {"observer": "q", "match": "notify"}, "do": "s", "status": "active",
                                   "contract": {"effects": [{"tool": "email", "risk": "external"}]}},
                        "old": {"when": {"observer": "q", "match": "old"}, "do": "s", "status": "retired"}}}
    assert standard.risk_map(doc) == {"refund": "destructive", "notify": "write"}


def test_new_skill_writes_the_standard_layout_by_default(tmp_path):
    assert main(["new-skill", "refund-check", "--out", str(tmp_path), "--action", "approve:destructive"]) == 0
    skill = load(tmp_path / "refund-check")
    assert skill.format == "system1-skills v0" and not skill.stale
    assert skill.space.actions["approve"].risk == "destructive"
    assert main(["new-skill", "refund-check", "--out", str(tmp_path), "--action", "approve:write"]) == 2
