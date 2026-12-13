"""The decision service (plan §7c), offline: recorded System 1 answers, a scripted System 2, the doclabel sample."""
import json

import pytest

from cascode.core import RecordedDecider
from cascode.s2.client import ScriptedSystem2
from cascode.serve import DecisionService, RequestError, app

SPAN = {"doc_id": "d1", "line_no": 0, "line": "The clerk receives the order form.", "start": 4, "end": 9}


def answer(choice, p):
    def policy(state, questions):
        out = {}
        for k, q in questions.items():
            crit = list(q.get("criteria") or {})
            pick = choice if choice in crit else ("set_type" if "set_type" in crit else crit[0])
            probs = {c: (p if c == pick else (1 - p) / max(len(crit) - 1, 1)) for c in crit}
            n = len(crit)
            out[k] = {"type": "choice", "choice": pick, "probabilities": probs,
                      "confidence": max(0.0, (p - 1 / n) / (1 - 1 / n)) if n > 1 else 1.0}
        return out
    return policy


@pytest.fixture
def make(tmp_path):
    made = []

    def _make(p, arm="s1_only", s2=None):
        svc = DecisionService("skills/doclabel", tmp_path / f"out{len(made)}", provider=RecordedDecider(answer("actor", p)),
                              system2=s2, arm=arm, model_id="recorded/test", calibration=None)
        made.append(svc)
        return svc
    yield _make
    for s in made:
        s.close()


def test_a_confident_answer_is_decided_and_never_executed(make):
    svc = make(0.97)
    r = svc.decide({"episode_id": "e1", "span": SPAN, "group": "d1", "situation": "chunk/nsubj"})
    assert r["status"] == "decided" and r["actor"] == "s1" and r["action"] == "set_type"
    assert r["params"] == {"type": "actor"} and r["risk"] == "write" and r["confidence"] > 0.7
    trace = json.loads((svc.out / "traces" / "serve-doclabel-e1.json").read_text())
    assert trace["serve"]["situation"] == "chunk/nsubj"


def test_an_unsure_answer_is_held_with_a_handoff_packet(make):
    svc = make(0.40)
    r = svc.decide({"episode_id": "e2", "span": SPAN})
    assert r["status"] == "held" and r["actor"] is None and r["handoff"]["reason"] == "no_confident_action"
    assert r["action"] == "set_type"         # System 1's own (refused) answer is reported, for the person


def test_pair_step_asks_system2_when_system1_is_unsure(make):
    s2 = ScriptedSystem2(lambda packet, md: {"mode": "step", "action": "set_type", "params": {"type": "data"}, "why": "w"})
    svc = make(0.40, arm="pair_step", s2=s2)
    r = svc.decide({"episode_id": "e3", "span": SPAN})
    assert r["status"] == "decided" and r["actor"] == "s2" and r["params"] == {"type": "data"}
    assert len(s2.prompts) == 1


def test_outcome_labels_system1s_own_answer_for_the_next_fit(make):
    svc = make(0.40)
    svc.decide({"episode_id": "e4", "span": SPAN, "group": "d1"})
    line = svc.outcome({"episode_id": "e4", "label_source": "human",
                        "correct": {"action": "set_type", "params": {"type": "actor"}}})
    assert line["label"] == "optimal" and line["group"] == "d1" and line["risk"] == "write"
    with pytest.raises(RequestError, match="already recorded"):        # one label per decision
        svc.outcome({"episode_id": "e4", "label_source": "human", "label": "wrong"})
    svc.decide({"episode_id": "e4b", "span": SPAN, "group": "d1"})
    svc.outcome({"episode_id": "e4b", "label_source": "human", "label": "wrong"})
    rows = [json.loads(x) for x in (svc.out / "decisions.jsonl").read_text().splitlines()]
    assert [r["label"] for r in rows] == ["optimal", "wrong"]
    from cascode.calibration import decisions_from_file
    fit_rows, counts = decisions_from_file(svc.out / "decisions.jsonl")
    assert len(fit_rows) == 2


def test_bad_requests_are_refused_without_deciding(make):
    svc = make(0.97)
    with pytest.raises(RequestError):
        svc.decide({"span": dict(SPAN, start=40, end=50)})
    with pytest.raises(RequestError):
        svc.decide({"raw": "not an object"})
    with pytest.raises(RequestError):
        svc.decide({"raw": {}, "observation": "not an object"})
    with pytest.raises(RequestError):
        svc.outcome({"episode_id": "nope", "label_source": "human", "label": "wrong"})
    with pytest.raises(RequestError):
        svc.decide({"episode_id": "../etc", "span": SPAN})
    assert svc.counts == {"decided": 0, "held": 0}


def test_http_routes(make):
    from starlette.testclient import TestClient
    svc = make(0.97)
    c = TestClient(app(svc))
    assert c.get("/health").json()["skill"] == "doclabel"
    r = c.post("/v1/s1/decide", json={"episode_id": "h1", "span": SPAN})
    assert r.status_code == 200 and r.json()["status"] == "decided"
    assert c.post("/v1/s1/decide", content=b"not json").status_code == 400
    assert c.post("/v1/s1/outcome", json={"episode_id": "h1", "label_source": "human", "label": "optimal"}).status_code == 200


def test_a_rephrase_is_not_a_thumbs_down(make):
    svc = make(0.40)
    svc.decide({"episode_id": "e5", "span": SPAN})
    svc.decide({"episode_id": "e6", "span": SPAN})
    svc.decide({"episode_id": "e7", "span": SPAN})
    for kind in ("rephrase", "retry", "silent", "nonsense"):     # judges nothing, writes nothing, uses up nothing
        with pytest.raises(RequestError):
            svc.outcome({"episode_id": "e7", "label_source": "human", "feedback": kind})
    assert svc.outcome({"episode_id": "e5", "label_source": "human", "feedback": "thumbs_down"})["label"] == "wrong"
    assert svc.outcome({"episode_id": "e6", "label_source": "human", "feedback": "accept"})["label"] == "optimal"
    assert len((svc.out / "decisions.jsonl").read_text().splitlines()) == 2


def test_outcome_takes_an_exact_episode_id_and_one_label_per_decision(make):
    """2026-12-12: outcome globbed `serve-*-{episode_id}.json` unvalidated, so `*` or a suffix labelled another episode,
    and the same episode could be labelled again and again to weigh the fit."""
    svc = make(0.97)
    svc.decide({"episode_id": "other-e9", "span": SPAN})
    for bad in ("e9", "*", "9", "her-e9", "../traces/serve-doclabel-other-e9", ""):
        with pytest.raises(RequestError):
            svc.outcome({"episode_id": bad, "label_source": "human", "label": "optimal"})
    assert not (svc.out / "decisions.jsonl").exists()
    assert svc.outcome({"episode_id": "other-e9", "label_source": "human", "label": "optimal"})["label"] == "optimal"
    for _ in range(3):
        with pytest.raises(RequestError, match="already recorded"):
            svc.outcome({"episode_id": "other-e9", "label_source": "oracle", "label": "optimal"})
    assert len((svc.out / "decisions.jsonl").read_text().splitlines()) == 1


FACT = {"passage": "I adopted Max, a beagle, last spring.", "subject": "I", "relation": "adopted", "object": "Max"}


@pytest.mark.parametrize("choice,p,status", [("keep_fact", 0.97, "decided"), ("drop_fact", 0.97, "decided"),
                                             ("keep_fact", 0.45, "held")])
def test_factcheck_keeps_or_drops_an_extracted_fact(tmp_path, choice, p, status):
    """skills/factcheck, as graphboard's Cognee task calls it: raw only, the skill's observer builds the state."""
    svc = DecisionService("skills/factcheck", tmp_path / "out", provider=RecordedDecider(answer(choice, p)),
                          model_id="recorded/test", calibration=None)
    try:
        r = svc.decide({"episode_id": "f1", "raw": FACT, "group": "chunk-1"})
    finally:
        svc.close()
    assert r["status"] == status and r["action"] == choice and r["risk"] == "write"
    trace = json.loads((tmp_path / "out" / "traces" / "serve-request-f1.json").read_text())
    assert "Fact: I | adopted | Max" in json.dumps(trace)
