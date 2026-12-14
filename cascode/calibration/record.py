"""Build, write, load and apply a calibration record (contracts §5.1, harness-spec §4).

Build: from labelled runs (traces + `evaluator/labels.jsonl`, one label source per fit), per effective
risk level: fewer than MIN_LABELS -> identity curve and no threshold (the host's applies); otherwise an
isotonic curve and a Wilson threshold at the host's target error. Both raw scores are fitted; the
record uses the one with the lower held-out ECE.

Load: the record is used only if every `bound_to` field matches the live binding, model, config,
observer and SKILL.md (skill-spec §5.6); otherwise None and the reason. `bound_to` holds hashes anyone who can
write the skill folder can compute, so a record found there (`calibration="auto"`) is also refused unless it is
signed: `<file>.sig` holds an HMAC-SHA256 of the file's bytes under the operator's key (`CASCODE_CALIBRATION_KEY`,
read from the environment, never written). `write` signs when the key is set. A record whose path the operator
names is trusted as named (2026-12-12: a forged calibration.json with thresholds of 0 let System 1 run every risk
level, and a Morphogen candidate could raise its own decided rate).

A record may also carry one offset per action (`bias`, fit.fit_bias), fitted when enough labelled decisions carry
the decider's probabilities and the correct action; the curves are then fitted on the re-picked choices.

Apply: `CalibratedGate` re-picks the action with the record's offsets, if any, then wraps the upstream gate (pinned, not edited). For an action of risk r it maps
the chosen raw score through r's curve and compares it with r's calibrated threshold, or the host
threshold when the record has none for r. finish/escalate verdicts pass through unchanged.
"""
from __future__ import annotations

import hashlib
import hmac
import json
import logging
import os
from collections import defaultdict
from datetime import datetime, timezone
from pathlib import Path

from ..core import ActionSpace, Gate
from ..core import ESCALATE, FINISH, NEXT_ACTION, Compiled
from ..core import Verdict
from ..core.util import prob

from ..contracts.models import BoundTo, Calibration, RiskCurve, ThresholdChoice
from .fit import (IDENTITY, NEVER, SCORES, Curve, apply_bias, choose_threshold, ece, fit_bias, isotonic, kfold_ece,
                  step_scores, wilson_upper)

MIN_LABELS = 200
KEY_ENV = "CASCODE_CALIBRATION_KEY"
_SIG_DOMAIN = b"cascode-calibration-v1\n"
log = logging.getLogger(__name__)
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


DECISION_LABELS = ("optimal", "acceptable", "wrong", "unknown")
LABEL_SOURCES = ("oracle", "replay", "human", "s2_audit")
RISKS = ("read", "write", "destructive")


def decisions_from_file(path: str | Path, source: str | None = None) -> tuple[list[dict], dict]:
    """Rows for `build` from a labelled-decision file (JSONL, one decision per line; format in
    docs/integrations/graphboard-answers.md "Formats"), with no run directory. Returns (rows, counts).

    Skipped, and counted: label `unknown`; split `heldout` (never fitted on); another label source than
    `source`. Refused (ValueError): a malformed line, or more than one label source with no `source` given."""
    rows, counts = [], {"lines": 0, "unknown": 0, "heldout": 0, "other_source": 0}
    sources = set()
    parsed = []
    for n, line in enumerate(Path(path).read_text().splitlines(), 1):
        if not line.strip():
            continue
        counts["lines"] += 1
        try:
            d = json.loads(line)
            risk, label, src = d["risk"], d["label"], d["label_source"]
            sc = d["scores"]
            conf = float(sc["confidence"])
            pch = float(sc.get("p_choice", conf))
            probs = {str(k): float(v) for k, v in (sc.get("probabilities") or {}).items()}
            correct, risks = d.get("correct"), d.get("risks") or {}
        except (KeyError, TypeError, ValueError, AttributeError) as exc:
            raise ValueError(f"line {n}: {exc!r}") from exc
        if risk not in RISKS or label not in DECISION_LABELS or src not in LABEL_SOURCES \
                or not (0.0 <= conf <= 1.0 and 0.0 <= pch <= 1.0) or d.get("split") not in (None, "train", "dev", "heldout") \
                or not all(0.0 <= v <= 1.0 for v in probs.values()) or not isinstance(risks, dict) \
                or not all(v in RISKS for v in risks.values()) or not (correct is None or isinstance(correct, str)):
            raise ValueError(f"line {n}: risk, label, label_source, split, a score, correct or risks is out of range")
        parsed.append((d, conf, pch))
        sources.add(src)
    if source is None:
        if len(sources) > 1:
            raise ValueError(f"more than one label_source {sorted(sources)}: choose one (one source per fit)")
        source = next(iter(sources), "oracle")
    for i, (d, conf, pch) in enumerate(parsed):
        if d["label_source"] != source:
            counts["other_source"] += 1
        elif d.get("split") == "heldout":
            counts["heldout"] += 1
        elif d["label"] == "unknown":
            counts["unknown"] += 1
        else:
            row = {"id": d.get("id"), "group": d.get("group"), "situation": d.get("situation"),
                   "risk": d["risk"], "wrong": d["label"] == "wrong", "scores": {"confidence": conf, "p_choice": pch}}
            probs = (d["scores"].get("probabilities") or {})
            if probs and d.get("correct") and d.get("risks"):      # enough to re-pick the action (fit_bias)
                row.update(probabilities={str(k): float(v) for k, v in probs.items()}, correct=d["correct"],
                           risks=dict(d["risks"]))
            rows.append(row)
    counts["rows"], counts["source"] = len(rows), source
    return rows, counts


def fold_of(row: dict, i: int) -> int:
    """0 or 1, stable, by the row's group (document, episode) so correlated decisions stay in one fold."""
    g = row.get("group") or row.get("run_id") or row.get("id") or f"#{i}"
    return hashlib.sha256(str(g).encode()).digest()[0] & 1


def held_back_bound(rows: list[dict], score: str, target: float) -> dict:
    """Two-fold cross-fit: on each fold fit the curve and choose the threshold; count the errors of the
    other fold's decisions at or above it. The Wilson bound of the pooled count is the honest bound for the
    procedure (the in-sample one is read off after scanning cut-offs, so it is optimistic)."""
    folds = [[], []]
    for i, r in enumerate(rows):
        folds[fold_of(r, i)].append(r)
    errors = n = 0
    for k in (0, 1):
        fit_on, test_on = folds[k], folds[1 - k]
        if not fit_on or not test_on:
            return {"upper95": 1.0, "n": 0, "errors": 0}
        curve = isotonic([r["scores"][score] for r in fit_on], [0.0 if r["wrong"] else 1.0 for r in fit_on])
        th = choose_threshold([curve(r["scores"][score]) for r in fit_on], [r["wrong"] for r in fit_on], target)
        if th.value >= NEVER:
            continue
        for r in test_on:
            if curve(r["scores"][score]) >= th.value:
                n += 1
                errors += int(r["wrong"])
    return {"upper95": wilson_upper(errors, n), "n": n, "errors": errors}


def build(rows: list[dict], bound_to: BoundTo, *, targets: dict[str, float] | None = None, source: str = "oracle",
          min_labels: int = MIN_LABELS, folds: int = 5, now: str | None = None) -> Calibration:
    targets = {**DEFAULT_TARGETS, **(targets or {})}
    rows, bias, bias_n = _rebias(rows, min_labels)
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
            hb = held_back_bound(v, score, targets[risk])
            ok = th.value < NEVER and hb["upper95"] <= targets[risk]
            thresholds[risk] = ThresholdChoice(
                value=round(th.value, 9) if ok else NEVER, target_error=th.target_error,
                coverage=round(th.coverage, 6) if ok else 0.0, error_upper95=round(hb["upper95"], 6),
                bound_from="held_back", held_back_n=hb["n"],
                value_in_sample=None if ok or th.value >= NEVER else round(th.value, 9),
                error_upper95_in_sample=round(th.error_upper95, 6))
        else:
            per_risk[risk] = RiskCurve(n_labels=len(v), knots=list(IDENTITY.knots), ece=round(ece(xs, ys), 6))
    body = {"contract": "c0", "bound_to": bound_to.model_dump(), "method": "isotonic" if fitted else "identity",
            "per_risk": {k: c.model_dump() for k, c in per_risk.items()},
            "thresholds": {k: t.model_dump() for k, t in thresholds.items()}, "labels_from": [source],
            "score": score, "score_ece": {k: round(v, 6) for k, v in score_ece.items()}}
    if bias:                                 # absent otherwise, so a record without one keeps its old id
        body.update(bias=bias, bias_n=bias_n)
    cid = hashlib.sha256(json.dumps(body, sort_keys=True).encode()).hexdigest()
    return Calibration(calibration_id=cid, created_at=now or datetime.now(timezone.utc).isoformat(timespec="seconds"),
                       **body)


def _rebias(rows: list[dict], min_labels: int) -> tuple[list[dict], dict | None, int]:
    """With at least `min_labels` rows that carry the decider's probabilities, the correct action and each action's
    risk: fit one offset per action (fit.fit_bias), then re-pick every such row's action, so its risk, score and
    right-or-wrong are the re-picked choice's. A row re-picked to an action with no risk (escalate) is a hand-off, not
    a decision: it leaves the fit. Other rows pass unchanged. (rows, bias or None, rows the bias was fitted on)"""
    usable = [r for r in rows if r.get("probabilities") and r.get("correct") and r.get("risks")]
    if len(usable) < min_labels:
        return rows, None, 0
    bias = fit_bias([(r["probabilities"], r["correct"]) for r in usable])
    if not bias:
        return rows, None, 0
    out = []
    for r in rows:
        if not (r.get("probabilities") and r.get("correct") and r.get("risks")):
            out.append(r)
            continue
        choice, q, conf = apply_bias(r["probabilities"], bias)
        if choice not in r["risks"]:
            continue
        out.append({**r, "risk": r["risks"][choice], "wrong": choice != r["correct"],
                    "scores": {"confidence": conf, "p_choice": q[choice]}})
    return out, bias, len(usable)


def _key(key: str | bytes | None = None) -> bytes | None:
    k = os.environ.get(KEY_ENV) if key is None else key
    if not k:
        return None
    return k.encode() if isinstance(k, str) else bytes(k)


def sig_path(path: str | Path) -> Path:
    path = Path(path)
    return path.with_name(path.name + ".sig")


def signature(data: bytes, key: bytes) -> str:
    return hmac.new(key, _SIG_DOMAIN + data, hashlib.sha256).hexdigest()


def sign(path: str | Path, key: str | bytes | None = None) -> Path | None:
    """Write `<path>.sig` for the file as it is now, under the operator's key; None (and no file) without a key."""
    path, k = Path(path), _key(key)
    sp = sig_path(path)
    if k is None:
        sp.unlink(missing_ok=True)            # a stale signature must not vouch for new bytes
        return None
    sp.write_text(signature(path.read_bytes(), k) + "\n")
    return sp


def verify(path: str | Path, key: str | bytes | None = None) -> str:
    """"" if `<path>.sig` is a valid signature of the file under the operator's key; else why not."""
    path, k = Path(path), _key(key)
    if k is None:
        return f"unsigned calibration refused: {KEY_ENV} is not set, so no record in the skill folder is trusted"
    sp = sig_path(path)
    if not sp.is_file():
        return f"unsigned calibration refused: no {sp.name}"
    if not hmac.compare_digest(sp.read_text().strip(), signature(path.read_bytes(), k)):
        return f"calibration refused: {sp.name} does not match the file under the operator's key"
    return ""


def write(cal: Calibration, path: str | Path, key: str | bytes | None = None) -> Path:
    path = Path(path)
    path.write_text(cal.model_dump_json(indent=1) + "\n")
    sign(path, key)
    return path


def load(path: str | Path, expected: BoundTo, *, signed: bool = False,
         key: str | bytes | None = None) -> tuple[Calibration | None, str]:
    """(record, "") if it exists, validates and is bound to `expected` (and, with `signed`, carries the operator's
    signature); else (None, why)."""
    path = Path(path)
    if not path.is_file():
        return None, "no calibration.json"
    if signed:
        why = verify(path, key)
        if why:
            log.warning("%s: %s", path, why)
            return None, why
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

    @property
    def plain(self) -> Gate:
        """The host's gate without the curve: for answers that are not the decision model's own scores (a cache, a kNN,
        a rule; `Decision.decider_scores` False). The curve was fitted on the decider's scores only."""
        return self.gate

    def judge(self, answers: dict, compiled: Compiled, space: ActionSpace) -> Verdict:
        na = answers.get(NEXT_ACTION) or {}
        bias = getattr(self.cal, "bias", None)
        if bias and na.get("probabilities"):      # re-pick first (a copy: the trace keeps the decider's own)
            choice, q, conf = apply_bias({k: prob(p) for k, p in na["probabilities"].items()}, bias)
            answers = {**answers, NEXT_ACTION: {**na, "choice": choice, "probabilities": q, "confidence": conf}}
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
                raw[NEXT_ACTION] = prob(p)          # clamped to [0, 1], NaN as 0, like the gate's own reading
        v.calibrated = {k: curve(float(x)) for k, x in raw.items() if x is not None}
        score = curve(min(float(x) for x in raw.values() if x is not None))
        t = self.cal.thresholds.get(risk)
        v.weakest = score
        v.threshold = t.value if t is not None else float(self.gate.thresholds.get(risk, 0.7))
        v.kind = "run" if score >= v.threshold else "refused"
        return v
