import json, subprocess, sys
from pathlib import Path

SCORE = Path(__file__).resolve().parents[1] / "scripts" / "morphogen" / "skill_score.py"


def test_scores_held_wrong_right(tmp_path):
    (tmp_path / "labels.jsonl").write_text("\n".join(json.dumps(x) for x in [
        {"case": "a", "action": "triage", "params": {"option": "urgent"}},
        {"case": "b", "params": {"option": "routine"}},
        {"case": "c", "params": {"option": "urgent"}},
        {"case": "d", "params": {"option": "urgent"}}]))
    run = [{"case": "a", "decided": True, "action": "triage", "params": {"option": "urgent"}},
           {"case": "b", "decided": True, "action": "triage", "params": {"option": "urgent"}},
           {"case": "c", "decided": False, "action": None, "params": None},
           {"case": "zz", "decided": True, "action": "triage", "params": {"option": "urgent"}}, {"cases": 4}]
    out = subprocess.run([sys.executable, str(SCORE)], input="\n".join(json.dumps(r) for r in run), capture_output=True, text=True,
                         env={"MORPHOGEN_PRIVATE": str(tmp_path), "PATH": ""}, check=True).stdout
    r = json.loads(out.splitlines()[-1])
    assert (r["right"], r["wrong"], r["held"]) == (0.25, 0.25, 0.5)     # d is absent from the run: held
    assert r["cases_expected"] == 4 and r["per_case"]["b"]["wrong"] == 1
