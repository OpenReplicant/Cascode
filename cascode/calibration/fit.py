"""Calibration fit (harness-spec §4): isotonic regression, ECE, k-fold, Wilson thresholds.

Pure Python (no numpy in the dependency set). The calibrated quantity is P(label != wrong) given a raw
score; the raw score is the gate's `weakest` judgment, computed one of two ways (contracts open
question 1, decided 2026-12-03: record both, calibrate on whichever has the lower held-out ECE):

    confidence  min over the step's judgments, next_action read as the binding's `confidence`
                (upstream's gate; rescaled (p - 1/n)/(1 - 1/n) for Perplexity Deciders and llama.cpp)
    p_choice    the same, with next_action read as `probabilities[choice]`
"""
from __future__ import annotations

import bisect
import math
from dataclasses import dataclass

NEXT_ACTION = "next_action"       # the key core.actions.NEXT_ACTION names; not imported, so this file stands alone

SCORES = ("confidence", "p_choice")


def step_scores(step: dict) -> dict[str, float] | None:
    """Both raw scores for one traced System 1 step, or None if it carries no judgments."""
    js = {j["key"]: float(j["raw"]) for j in step.get("judgments") or [] if j.get("raw") is not None}
    if not js:
        return None
    na = (step.get("answers") or {}).get(NEXT_ACTION) or {}
    probs = na.get("probabilities") or {}
    p = probs.get(na.get("choice"))
    alt = dict(js)
    if NEXT_ACTION in alt and p is not None:
        alt[NEXT_ACTION] = float(p)
    return {"confidence": min(js.values()), "p_choice": min(alt.values())}


# ---------------------------------------------------------------- isotonic (pool adjacent violators)

@dataclass
class Curve:
    knots: list[tuple[float, float]]       # monotone; piecewise linear between knots, flat outside

    def __call__(self, x: float) -> float:
        xs = [k[0] for k in self.knots]
        if x <= xs[0]:
            return self.knots[0][1]
        if x >= xs[-1]:
            return self.knots[-1][1]
        i = bisect.bisect_right(xs, x)
        (x0, y0), (x1, y1) = self.knots[i - 1], self.knots[i]
        return y0 if x1 == x0 else y0 + (y1 - y0) * (x - x0) / (x1 - x0)


IDENTITY = Curve([(0.0, 0.0), (1.0, 1.0)])


def isotonic(xs: list[float], ys: list[float]) -> Curve:
    """Non-decreasing least-squares fit of ys on xs. Knots at each block's lowest and highest x."""
    if not xs:
        return IDENTITY
    pts = sorted(zip(xs, ys))
    # merge equal x first (ties must share one value)
    blocks: list[list[float]] = []          # [sum_y, n, x_lo, x_hi]
    for x, y in pts:
        if blocks and blocks[-1][3] == x:
            blocks[-1][0] += y
            blocks[-1][1] += 1
        else:
            blocks.append([y, 1, x, x])
        while len(blocks) > 1 and blocks[-2][0] / blocks[-2][1] > blocks[-1][0] / blocks[-1][1]:
            s, n, _, hi = blocks.pop()
            blocks[-1][0] += s
            blocks[-1][1] += n
            blocks[-1][3] = hi
    knots: list[tuple[float, float]] = []
    for s, n, lo, hi in blocks:
        v = s / n
        knots.append((lo, v))
        if hi != lo:
            knots.append((hi, v))
    return Curve(knots)


def ece(preds: list[float], ys: list[float], bins: int = 10) -> float:
    """Expected calibration error, equal-width bins over the prediction."""
    n = len(preds)
    if not n:
        return 0.0
    acc: dict[int, list[float]] = {}
    for p, y in zip(preds, ys):
        b = acc.setdefault(min(int(p * bins), bins - 1), [0.0, 0.0, 0])
        b[0] += p
        b[1] += y
        b[2] += 1
    return sum(abs(sp - sy) for sp, sy, _ in acc.values()) / n


def kfold_ece(xs: list[float], ys: list[float], k: int = 5) -> tuple[float, float]:
    """(held-out ECE of the isotonic fit, ECE of the identity map) over k interleaved folds.

    Folds are by position after sorting on x with a stable index tiebreak, so the result is deterministic.
    """
    order = sorted(range(len(xs)), key=lambda i: (xs[i], i))
    preds = [0.0] * len(xs)
    for f in range(k):
        test = set(order[f::k])
        train = [i for i in range(len(xs)) if i not in test]
        curve = isotonic([xs[i] for i in train], [ys[i] for i in train])
        for i in test:
            preds[i] = curve(xs[i])
    return ece(preds, ys), ece(list(xs), ys)


# ---------------------------------------------------------------- thresholds

def wilson_upper(errors: int, n: int, z: float = 1.959964) -> float:
    if n == 0:
        return 1.0
    p = errors / n
    den = 1 + z * z / n
    centre = p + z * z / (2 * n)
    half = z * math.sqrt(p * (1 - p) / n + z * z / (4 * n * n))
    return min(1.0, (centre + half) / den)


NEVER = 1.01    # a threshold no calibrated score reaches: nothing of this risk auto-runs


@dataclass
class Threshold:
    value: float
    target_error: float
    coverage: float
    error_upper95: float


def choose_threshold(scores: list[float], wrong: list[bool], target: float, *, refine: bool = False) -> Threshold:
    """Smallest t such that the Wilson 95% upper bound of the error rate among decisions with score >= t
    is <= target. Coverage = share of decisions with score >= t. None qualifies -> NEVER, coverage 0.

    `refine` (from graphboard's decision calibration, 2026-12-09): the region never reaches below where the isotonic curve
    of correctness says the other answer is at least as likely (curve <= 0.5). Without it, many easy cases far above can
    pull the Wilson bound under the target and the threshold down into scores where the model is mostly wrong."""
    n_all = len(scores)
    pts = sorted(zip(scores, wrong), key=lambda p: p[0])
    if refine and pts:
        curve = isotonic([x for x, _ in pts], [0.0 if w else 1.0 for _, w in pts])
        above = [x for x, _ in pts if curve(x) > 0.5]
        if not above:
            return Threshold(value=NEVER, target_error=target, coverage=0.0, error_upper95=1.0)
        pts = [p for p in pts if p[0] >= min(above)]
        n_all_total, n_all = n_all, len(pts)
    else:
        n_all_total = n_all
    suffix_err = [0] * (n_all + 1)          # errors among pts[i:]
    for j in range(n_all - 1, -1, -1):
        suffix_err[j] = suffix_err[j + 1] + int(pts[j][1])
    best = None
    i = 0
    while i < n_all:
        t = pts[i][0]
        n, e = n_all - i, suffix_err[i]
        ub = wilson_upper(e, n)
        if ub <= target:
            best = Threshold(value=t, target_error=target, coverage=n / n_all_total, error_upper95=ub)
            break
        while i < n_all and pts[i][0] == t:
            i += 1
    if best is None:
        return Threshold(value=NEVER, target_error=target, coverage=0.0, error_upper95=1.0)
    return best


def widest(points: list[tuple[float, bool]], target: float) -> dict | None:
    """The lowest score from which every point of POINTS, [(score, right)], can be accepted with the Wilson 95% upper bound
    on the error within TARGET, never below where the curve says wrong is as likely (`choose_threshold(refine=True)`).
    {at, accepted, errors, upper}, or None if there is no such score. Graphboard's decision lines use this."""
    th = choose_threshold([s for s, _ in points], [not r for _, r in points], target, refine=True)
    if th.value >= NEVER:
        return None
    taken = [r for s, r in points if s >= th.value]
    errors = sum(not r for r in taken)
    return {"at": th.value, "accepted": len(taken), "errors": errors, "upper": wilson_upper(errors, len(taken))}


# ---------------------------------------------------------------- per-action bias (the decision boundary)
# The curve and threshold only decide whether the chosen action runs; they never change which action is chosen. A
# decision model can rank well and still lean to one action (the manager's triage, Substrate S-263: AUROC 0.80, but it
# picks "reply" for most turns a person meant as "work"). One offset per action, added to the log-probabilities before
# the argmax, moves the boundary: fitted by maximum likelihood of the correct action (bias-corrected calibration,
# Alexandari et al. 2020, without the temperature, which an argmax ignores).

def fit_bias(rows: list[tuple[dict[str, float], str]], *, l2: float = 1e-3, steps: int = 3000) -> dict[str, float]:
    """Offsets {action: b} from (probabilities, correct action) pairs. Only actions named correct somewhere get an
    offset (the others, escalate included, stay at 0); the L2 term keeps them finite. Gradient ascent on the mean
    log-likelihood, which is concave in b."""
    rows = [(p, y) for p, y in rows if y in p]
    free = sorted({y for _, y in rows})
    if len(free) < 2:
        return {}
    logs = [{k: math.log(max(float(v), 1e-12)) for k, v in p.items()} for p, _ in rows]
    b = dict.fromkeys(free, 0.0)
    n = len(rows)
    for _ in range(steps):
        grad = {a: -l2 * b[a] for a in free}
        for z, (_, y) in zip(logs, rows):
            q = _softmax({k: v + b.get(k, 0.0) for k, v in z.items()})
            for a in free:
                grad[a] += ((a == y) - q.get(a, 0.0)) / n
        for a in free:
            b[a] += 1.0 * grad[a]
        if max(abs(g) for g in grad.values()) < 1e-7:
            break
    m = sum(b.values()) / len(b)            # only differences matter among the free actions; centre them
    return {a: round(v - m, 6) for a, v in b.items()}


def apply_bias(probs: dict[str, float], bias: dict[str, float]) -> tuple[str, dict[str, float], float]:
    """(choice, probabilities, confidence) after the offsets; confidence rescaled like the decider's,
    (p - 1/n)/(1 - 1/n)."""
    q = _softmax({k: math.log(max(float(v), 1e-12)) + bias.get(k, 0.0) for k, v in probs.items()})
    choice = max(q, key=lambda k: (q[k], k))
    n = len(q)
    conf = q[choice] if n < 2 else max(0.0, (q[choice] - 1 / n) / (1 - 1 / n))
    return choice, q, conf


def _softmax(z: dict[str, float]) -> dict[str, float]:
    m = max(z.values())
    e = {k: math.exp(v - m) for k, v in z.items()}
    s = sum(e.values())
    return {k: v / s for k, v in e.items()}
