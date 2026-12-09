"""`cascode run --profile FILE`: the cascade is composed in a profile; its description and hash reach the traces and the summary,
and a calibration is bound to the hash."""
import json

from cascode.cli import main
from cascode.contracts import Run

PROFILE = '''
from cascode.core import ExactCache, first

def cascade(env):
    return first(cache=ExactCache(store=env.store), model=env.decider)
'''
OTHER = PROFILE.replace("first(cache=ExactCache(store=env.store), model=env.decider)", "first(model=env.decider)")


def _run(tmp_path, name, profile_text):
    prof = tmp_path / f"{name}.py"
    prof.write_text(profile_text)
    out = tmp_path / name
    assert main(["run", "--arm", "s1_only", "--seeds", "0-4", "--policy", "perfect", "--profile", str(prof), "--out", str(out)]) == 0
    return out


def test_profile_composition_is_recorded_in_traces_and_summary(tmp_path):
    out = _run(tmp_path, "a", PROFILE)
    summary = json.loads((out / "summary.json").read_text())
    assert summary["episodes"] == 5 and summary["success"] == 5
    assert [t["name"] for t in summary["cascade"]["describe"]["first"]] == ["cache", "model"]
    for p in (out / "traces").glob("*.json"):
        t = json.loads(p.read_text())
        Run.model_validate(t)
        assert t["versions"]["cascade_hash"] == summary["cascade"]["hash"]
        assert t["versions"]["cascade"] == summary["cascade"]["describe"]
    assert _run(tmp_path, "b", OTHER) and \
        json.loads((tmp_path / "b" / "summary.json").read_text())["cascade"]["hash"] != summary["cascade"]["hash"]


def test_no_profile_leaves_versions_unchanged(tmp_path):
    out = tmp_path / "plain"
    assert main(["run", "--arm", "s1_only", "--seeds", "0-1", "--policy", "perfect", "--out", str(out)]) == 0
    t = json.loads(next((out / "traces").glob("*.json")).read_text())
    assert "cascade_hash" not in t["versions"] and json.loads((out / "summary.json").read_text())["cascade"] is None


def test_calibration_is_bound_to_the_cascade_hash(tmp_path):
    from cascode.calibration import record as calrec
    from cascode.experiment.runner import DEFAULT_SKILL
    from cascode.models import bound_to
    from cascode.skill.loader import load
    skill = load(DEFAULT_SKILL)
    rows = [{"run_id": "r", "step": i, "risk": "read", "wrong": i % 7 == 0, "scores": {"p_choice": i / 300, "confidence": i / 300},
             "binding": "B2", "model": "m"} for i in range(300)]
    cal = calrec.build(rows, bound_to(skill, "B2", "m", "obs", "abc"), source="oracle")
    path = calrec.write(cal, tmp_path / "cal.json")
    assert calrec.load(path, bound_to(skill, "B2", "m", "obs", "abc"))[0] is not None
    for other in ("xyz", None):
        got, why = calrec.load(path, bound_to(skill, "B2", "m", "obs", other))
        assert got is None and "cascade_hash" in why
