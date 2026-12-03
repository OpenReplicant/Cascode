"""Build, write, load and apply a calibration record (contracts §5.1, harness-spec §4).

Build: from labelled runs (traces + `evaluator/labels.jsonl`, one label source per fit), per effective
risk level: fewer than MIN_LABELS -> identity curve and no threshold (the host's applies); otherwise an
isotonic curve and a Wilson threshold at the host's target error. Both raw scores are fitted; the
record uses the one with the lower held-out ECE.

Load: the record is used only if every `bound_to` field matches the live binding, model, config,
observer and SKILL.md (skill-spec §5.6); otherwise None and the reason.

Apply: `CalibratedGate` wraps the upstream gate (pinned, not edited). For an action of risk r it maps
the chosen raw score through r's curve and compares it with r's calibrated threshold, or the host
threshold when the record has none for r. finish/escalate verdicts pass through unchanged.
"""
from __future__ import annotations

import hashlib
import json
from collections import defaultdict
from datetime import datetime, timezone
from pathlib import Path

from systemone_harness import ActionSpace, Gate
from systemone_harness.actions import ESCALATE, FINISH, NEXT_ACTION, Compiled
from systemone_harness.gate import Verdict

from ..contracts.models import BoundTo, Calibration, RiskCurve, ThresholdChoice
from .fit import IDENTITY, SCORES, Curve, choose_threshold, ece, isotonic, kfold_ece, step_scores

MIN_LABELS = 200
DEFAULT_TARGETS = {"read": 0.10, "write": 0.03, "destructive": 0.005}


def labelled_decisions(run_dirs: list[str | Path], space: ActionSpace, source: str = "oracle") -> list[dict]:
    """One row per System 1 step with an action of the space and a label from `source` (not unknown):
    {run_id, step, risk, wrong, scores, binding, model}."""
    rows = []
    for d in map(Path, run_dirs):
        labels = {}
        lp = d / "evaluator" / "labels.jsonl"
        for line in lp.read_text().splitlines():
            lab = json.loads(line)
            if lab["source"] == source:
                labels[(lab["run_id"], lab["step"])] = lab["label"]
        for p in sorted((d / "traces").glob("*.json")):
            t = json.loads(p.read_text())
            for i, s in enumerate(t["steps"]):
                if s.get("actor") != "s1" or s["action"] not in space.actions:
                    continue
                lab = labels.get((t["run_id"], i))
                sc = step_scores(s)
                if lab in (None, "unknown") or sc is None:
                    continue
                rows.append({"run_id": t["run_id"], "step": i, "risk": space.actions[s["action"]].risk,
                             "wrong": lab == "wrong", "scores": sc, "binding": s.get("binding"),
                             "model": s.get("served_model") or t.get("served_model") or ""})
    return rows


def build(rows: list[dict], bound_to: BoundTo, *, targets: dict[str, float] | None = None, source: str = "oracle",
          min_labels: int = MIN_LABELS, folds: int = 5, now: str | None = None) -> Calibration:
    targets = {**DEFAULT_TARGETS, **(targets or {})}
    by_risk: dict[str, list[dict]] = defaultdict(list)
    for r in rows:
        by_risk[r["risk"]].append(r)
    fitted = {k: v for k, v in by_risk.items() if len(v) >= min_labels}

    # choose the score: pooled held-out ECE over fitted risks (identity ECE over all rows if none fitted)
    score_ece: dict[str, float] = {}
    for sc in SCORES:
        if fitted:
            num = sum(kfold_ece([r["scores"][sc] for r in v], [0.0 if r["wrong"] else 1.0 for r in v], folds)[0] * len(v)
                      for v in fitted.values())
            score_ece[sc] = num / sum(len(v) for v in fitted.values())
        else:
            score_ece[sc] = ece([r["scores"][sc] for r in rows], [0.0 if r["wrong"] else 1.0 for r in rows])
    score = min(SCORES, key=lambda s: (score_ece[s], SCORES.index(s)))

    per_risk, thresholds = {}, {}
    for risk, v in sorted(by_risk.items()):
        xs = [r["scores"][score] for r in v]
        ys = [0.0 if r["wrong"] else 1.0 for r in v]
        if risk in fitted:
            curve = isotonic(xs, ys)
            held_out, _ = kfold_ece(xs, ys, folds)
            per_risk[risk] = RiskCurve(n_labels=len(v), knots=[(round(a, 9), round(b, 9)) for a, b in curve.knots],
                                       ece=round(held_out, 6))
            th = choose_threshold([curve(x) for x in xs], [r["wrong"] for r in v], targets[risk])
            thresholds[risk] = ThresholdChoice(value=round(th.value, 9), target_error=th.target_error,
                                               coverage=round(th.coverage, 6), error_upper95=round(th.error_upper95, 6))
        else:
            per_risk[risk] = RiskCurve(n_labels=len(v), knots=list(IDENTITY.knots), ece=round(ece(xs, ys), 6))
    body = {"contract": "c0", "bound_to": bound_to.model_dump(), "method": "isotonic" if fitted else "identity",
            "per_risk": {k: c.model_dump() for k, c in per_risk.items()},
            "thresholds": {k: t.model_dump() for k, t in thresholds.items()}, "labels_from": [source],
            "score": score, "score_ece": {k: round(v, 6) for k, v in score_ece.items()}}
    cid = hashlib.sha256(json.dumps(body, sort_keys=True).encode()).hexdigest()
    return Calibration(calibration_id=cid, created_at=now or datetime.now(timezone.utc).isoformat(timespec="seconds"),
                       **body)


def write(cal: Calibration, path: str | Path) -> Path:
    path = Path(path)
    path.write_text(cal.model_dump_json(indent=1) + "\n")
    return path


def load(path: str | Path, expected: BoundTo) -> tuple[Calibration | None, str]:
    """(record, "") if it exists, validates and is bound to `expected`; else (None, why)."""
    path = Path(path)
    if not path.is_file():
        return None, "no calibration.json"
    try:
        cal = Calibration.model_validate_json(path.read_text())
    except Exception as exc:  # noqa: BLE001
        return None, f"invalid calibration.json: {exc}"
    got, want = cal.bound_to.model_dump(), expected.model_dump()
    diff = [k for k in want if got.get(k) != want[k]]
    if diff:
        return None, "bound_to mismatch: " + ", ".join(diff)
    return cal, ""


class CalibratedGate:
    """The upstream gate's verdict, re-thresholded on the calibrated score (see module doc)."""

    def __init__(self, gate: Gate, cal: Calibration):
        self.gate, self.cal = gate, cal
        self.curves = {r: Curve([tuple(k) for k in c.knots]) for r, c in cal.per_risk.items()}

    @property
    def thresholds(self) -> dict:
        return self.gate.thresholds

    def judge(self, answers: dict, compiled: Compiled, space: ActionSpace) -> Verdict:
        v = self.gate.judge(answers, compiled, space)
        v.calibrated = {}                    # key -> calibrated value, for the trace's judgments
        if v.kind not in ("run", "refused") or v.action in (FINISH, ESCALATE) or v.action not in space.actions \
                or v.action not in compiled.feasible or v.weakest is None:
            return v
        risk = space.actions[v.action].risk
        curve = self.curves.get(risk, IDENTITY)
        raw = dict(v.judgments)
        if self.cal.score == "p_choice":
            na = answers.get(NEXT_ACTION) or {}
            p = (na.get("probabilities") or {}).get(na.get("choice"))
            if p is not None:
                raw[NEXT_ACTION] = float(p)
        v.calibrated = {k: curve(float(x)) for k, x in raw.items() if x is not None}
        score = curve(min(float(x) for x in raw.values() if x is not None))
        t = self.cal.thresholds.get(risk)
        v.weakest = score
        v.threshold = t.value if t is not None else float(self.gate.thresholds.get(risk, 0.7))
        v.kind = "run" if score >= v.threshold else "refused"
        return v
