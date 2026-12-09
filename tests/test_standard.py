"""The system1-skills standard (v0), the only skill layout: the built-in skills are in it, pins catch edits, risk maps
both ways (s1-specs/modules.md Changes 2026-12-07). The converted skills were proven step-for-step identical to the
old layout before it was removed (commit e94714f)."""
import shutil
from pathlib import Path

import pytest
import yaml

from cascode.cli import main
from cascode.skill import standard
from cascode.skill.loader import load

SKILLS = Path(__file__).resolve().parents[1] / "skills"


@pytest.mark.parametrize("name", ["order-desk", "babyai", "doclabel"])
def test_the_built_in_skills_are_standard_and_pinned(name):
    skill = load(SKILLS / name)
    assert skill.format == "system1-skills v0" and not skill.stale and not skill.validation_errors


def test_the_standard_core_is_what_its_tools_read():
    doc = yaml.safe_load((SKILLS / "order-desk" / "system1.yaml").read_text())
    assert doc["system1"] == "v0" and doc["fallback"] == "model"
    assert doc["policies"]["ship"]["contract"]["effects"] == [{"tool": "ship", "risk": "irreversible"}]
    assert doc["policies"]["ship"]["when"] == {"observer": "next-action", "match": "ship", "min_confidence": 0.9}
    adapter = doc["observers"]["next-action"]["adapters"]["cascode"]
    assert (SKILLS / "order-desk" / adapter).is_file() and not adapter.endswith(".py")   # the reference runner defers


def test_an_edit_makes_the_skill_stale_until_pinned(tmp_path):
    d = tmp_path / "order-desk"
    shutil.copytree(SKILLS / "order-desk", d, ignore=shutil.ignore_patterns("__pycache__", "calibration.json"))
    obs = d / "observers" / "state.py"
    obs.write_text(obs.read_text() + "\n# edited\n")
    assert any("state.py" in r for r in load(d).stale_reasons)
    assert main(["pin", str(d)]) == 0
    assert not load(d).stale


def test_a_folder_without_system1_yaml_is_not_a_system1_skill(tmp_path):
    (tmp_path / "plain").mkdir()
    (tmp_path / "plain" / "SKILL.md").write_text("---\nname: plain\ndescription: An ordinary Agent Skill.\n---\n")
    with pytest.raises(ValueError, match="system1.yaml"):
        load(tmp_path / "plain")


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
