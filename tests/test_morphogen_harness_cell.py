"""The `cascode-harness` cell's scorer (scripts/morphogen/harness_score.py): standard library, seeds missing or
crashed count as not completed, unexpected seeds are ignored."""
import importlib.util
from pathlib import Path

spec = importlib.util.spec_from_file_location("harness_score", Path(__file__).parent.parent / "scripts/morphogen/harness_score.py")
hs = importlib.util.module_from_spec(spec)
spec.loader.exec_module(hs)


def test_score():
    out = ['{"case": "0", "group": "0", "status": "completed", "reason": "environment_terminal", "steps": 9}',
           '{"case": "1", "group": "1", "status": "harness_error", "error": "ValidationError"}',
           '{"case": "9", "group": "9", "status": "completed"}', "noise", '{"seeds": 3}']
    r = hs.score(out, ["0", "1", "2"])
    assert r["completed"] == 1 / 3 and r["cases_seen"] == 2
    assert {k: v["completed"] for k, v in r["per_case"].items()} == {"0": 1, "1": 0, "2": 0}


def test_the_scorer_imports_nothing_of_the_harness():
    src = (Path(__file__).parent.parent / "scripts/morphogen/harness_score.py").read_text()
    assert "cascode" not in src.split('"""', 2)[2]
