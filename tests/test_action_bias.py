"""One offset per action, fitted from labelled decisions, moves the decision boundary (fit.fit_bias; the record's
`bias`). The curve and threshold alone can only hold a choice; Substrate S-263's triage needed the choice moved: the
decider ranked turns well (AUROC 0.80) but picked "reply" for most turns that were "work"."""
import json
import math
import random

from cascode.calibration import record as calrec
from cascode.calibration.fit import apply_bias, fit_bias
from cascode.calibration.record import build, decisions_from_file
from cascode.contracts.models import BoundTo
from cascode.core import RecordedDecider
from cascode.models import bound_to
from cascode.serve import DecisionService

BOUND = {"binding": "systemone", "model": "local/flash", "config_version": 1, "config_sha256": "c" * 64,
         "observer_sha256": None, "skill_md_sha256": "s" * 64}
FACT = {"passage": "I adopted Max, a beagle, last spring.", "subject": "I", "relation": "adopted", "object": "Max"}


def leaning(n, rng, lean=-2.5):
    """Decisions from a decider that ranks well but under-weights "work" by `lean` in log-odds, plus a little escalate.
    Returns (probabilities, correct action) pairs."""
    out = []
    for _ in range(n):
        y = "work" if rng.random() < 0.65 else "reply"
        z = rng.gauss(1.5 if y == "work" else -1.5, 1.2) + lean          # log-odds of work over reply, as the decider has it
        pw = 1 / (1 + math.exp(-z))
        out.append(({"reply": 0.97 * (1 - pw), "work": 0.97 * pw, "escalate": 0.03}, y))
    return out


def accuracy(pairs, bias):
    return sum(apply_bias(p, bias)[0] == y for p, y in pairs) / len(pairs)


def test_fit_bias_undoes_a_lean_and_raises_accuracy_on_unseen_decisions():
    rng = random.Random(7)
    train, test = leaning(600, rng), leaning(600, rng)
    bias = fit_bias(train)
    assert set(bias) == {"reply", "work"}                                # escalate was never correct: no offset
    assert 2.0 < bias["work"] - bias["reply"] < 3.2                     # the planted lean was 2.5
    assert accuracy(test, {}) < 0.6 < 0.8 < accuracy(test, bias)


def test_apply_bias_rescales_confidence_like_the_decider():
    choice, q, conf = apply_bias({"reply": 0.9, "work": 0.05, "escalate": 0.05}, {})
    assert choice == "reply" and abs(sum(q.values()) - 1) < 1e-9 and abs(conf - (0.9 - 1 / 3) / (2 / 3)) < 1e-9
    assert apply_bias({"reply": 0.9, "work": 0.05, "escalate": 0.05}, {"work": 3.0, "reply": -3.0})[0] == "work"


def test_fit_bias_needs_two_correct_actions():
    assert fit_bias([({"a": 0.9, "b": 0.1}, "a")] * 50) == {}


def lines(pairs, risks={"reply": "read", "work": "write"}):
    out = []
    for i, (p, y) in enumerate(pairs):
        choice = max(p, key=p.get)
        if choice not in risks:
            continue
        out.append({"id": f"d{i}", "group": f"g{i % 40}", "risk": risks[choice], "label_source": "s2_audit",
                    "label": "acceptable" if choice == y else "wrong", "correct": y, "risks": risks,
                    "scores": {"confidence": (p[choice] - 1 / 3) / (2 / 3), "probabilities": p}})
    return out


def test_build_fits_the_bias_then_the_curves_on_the_repicked_choices(tmp_path):
    rng = random.Random(11)
    f = tmp_path / "d.jsonl"
    f.write_text("".join(json.dumps(x) + "\n" for x in lines(leaning(800, rng))))
    rows, counts = decisions_from_file(f)
    cal = build(rows, BoundTo(**BOUND), min_labels=200)
    assert cal.bias and cal.bias_n == counts["rows"] and cal.bias["work"] > cal.bias["reply"]
    # before the bias most rows were "reply" (read); re-picked, most are "work" (write), and fewer are wrong
    before = sum(r["wrong"] for r in rows)
    after = sum(r["wrong"] for r in calrec._rebias(rows, 200)[0])
    assert after < before * 0.6
    assert cal.per_risk["write"].n_labels > cal.per_risk["read"].n_labels


def test_without_probabilities_the_record_is_as_before():
    rows = [{"risk": "read", "wrong": i % 9 == 0, "scores": {"confidence": i / 300, "p_choice": i / 300},
             "group": f"g{i % 30}"} for i in range(300)]
    cal = build(rows, BoundTo(**BOUND), now="t")
    assert cal.bias is None and "bias" not in json.loads(cal.model_dump_json(exclude_none=True))


def favours(first):
    """A decider that always prefers `first` a little."""
    def policy(state, questions):
        out = {}
        for k, q in questions.items():
            crit = list(q.get("criteria") or {})
            probs = {c: (0.5 if c == first else 0.5 / max(len(crit) - 1, 1)) for c in crit}
            out[k] = {"type": "choice", "choice": first, "probabilities": probs,
                      "confidence": (0.5 - 1 / len(crit)) / (1 - 1 / len(crit))}
        return out
    return policy


def test_the_gate_repicks_and_the_outcome_line_carries_what_a_refit_needs(tmp_path):
    def svc(out, calibration):
        return DecisionService("skills/factcheck", tmp_path / out, provider=RecordedDecider(favours("keep_fact")),
                               model_id="recorded/test", calibration=calibration)
    probe = svc("probe", None)
    first = probe.decide({"episode_id": "e0", "raw": FACT})
    assert first["action"] == "keep_fact"
    assert set(first["probabilities"]) >= {"keep_fact", "drop_fact"}     # the decider's own, in the response
    line = probe.outcome({"episode_id": "e0", "label_source": "human", "correct": {"action": "drop_fact", "params": {}}})
    assert line["label"] == "wrong" and line["correct"] == "drop_fact"
    assert set(line["scores"]["probabilities"]) >= {"keep_fact", "drop_fact"}
    assert line["risks"] == {"keep_fact": "write", "drop_fact": "write"}
    cal = build([], bound_to(probe.skill, probe.binding, probe.model_id, probe._observer.sha256))
    probe.close()

    path = tmp_path / "calibration.json"
    calrec.write(cal.model_copy(update={"bias": {"keep_fact": -2.0, "drop_fact": 2.0}}), path)
    s = svc("biased", path)
    try:
        assert s.cal is not None, s.cal_why
        r = s.decide({"episode_id": "e1", "raw": FACT})
        assert r["action"] == "drop_fact"                                 # the offsets moved the choice
        trace = json.loads(next((s.out / "traces").glob("*-e1.json")).read_text())
        step = next(x for x in trace["steps"] if x.get("actor") == "s1")
        assert step["answers"]["next_action"]["choice"] == "keep_fact"    # the trace keeps the decider's own answer
    finally:
        s.close()
