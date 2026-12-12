"""cascode skillrun, Morphogen's workload for a skill, offline: what it prints, and that a label in the cases never decides."""
import json

from cascode import skillrun
from cascode.core import RecordedDecider

SPAN = {"doc_id": "d1", "line_no": 0, "line": "The clerk receives the order form.", "start": 4, "end": 9}


def recorded(choice, p, seen=None):
    def policy(state, questions):
        if seen is not None:
            seen.append(json.dumps(state, default=str))
        out = {}
        for k, q in questions.items():
            crit = list(q.get("criteria") or {})
            pick = choice if choice in crit else ("set_type" if "set_type" in crit else crit[0])
            probs = {c: (p if c == pick else (1 - p) / max(len(crit) - 1, 1)) for c in crit}
            n = len(crit)
            out[k] = {"type": "choice", "choice": pick, "probabilities": probs,
                      "confidence": max(0.0, (p - 1 / n) / (1 - 1 / n)) if n > 1 else 1.0}
        return out
    return RecordedDecider(policy)


def test_one_line_per_case_then_the_count():
    cases = [{"case": "a", "group": "d1", "span": SPAN}, {"case": "b", "span": SPAN}]
    lines = skillrun.run("skills/doclabel", cases, recorded("actor", 0.97))
    assert [l.get("case") for l in lines[:2]] == ["a", "b"]
    assert lines[0]["group"] == "d1" and lines[1]["group"] == "b"          # a case without a group is its own
    assert lines[0]["decided"] and lines[0]["action"] == "set_type" and lines[0]["params"] == {"type": "actor"}
    assert lines[-1] == {"cases": 2}


def test_an_unsure_case_is_reported_held_not_guessed():
    lines = skillrun.run("skills/doclabel", [{"case": "a", "span": SPAN}], recorded("actor", 0.34))
    assert lines[0]["decided"] is False and lines[0]["action"] is None and lines[0]["params"] is None


def test_an_answer_left_in_the_cases_never_reaches_the_decision(monkeypatch):
    from cascode.serve import DecisionService
    requests, decide = [], DecisionService.decide
    monkeypatch.setattr(DecisionService, "decide", lambda self, req: (requests.append(json.dumps(req)), decide(self, req))[1])
    case = {"case": "a", "span": SPAN, "situation": "chunk/nsubj", "expected": "LEAKED-ANSWER", "label": "LEAKED-ANSWER",
            "action": "LEAKED-ANSWER", "params": {"type": "LEAKED-ANSWER"}}
    skillrun.run("skills/doclabel", [case], recorded("actor", 0.97))
    assert requests and not any("LEAKED-ANSWER" in r for r in requests)
    assert "chunk/nsubj" in requests[0]                                    # what the decision may know still arrives


def test_the_command_reads_cases_from_morphogen_inputs(tmp_path, monkeypatch, capsys):
    (tmp_path / "cases.jsonl").write_text(json.dumps({"case": "a", "span": SPAN}) + "\n")
    monkeypatch.setenv("MORPHOGEN_INPUTS", str(tmp_path))
    monkeypatch.setattr("cascode.models.make_s1", lambda wire, model: (recorded("actor", 0.97), "test"))
    from cascode.cli import main
    assert main(["skillrun", "skills/doclabel"]) == 0
    out = [json.loads(l) for l in capsys.readouterr().out.splitlines()]
    assert out[0]["case"] == "a" and out[-1] == {"cases": 1}
