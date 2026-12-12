"""Gate (modules.md §6): is the decision sure enough for the action's risk?

The measure is the weakest judgment the action depends on (the action's probability and each
parameter's), compared with the threshold for its risk level. One shaky judgment is enough to refuse.
"""
from __future__ import annotations

from dataclasses import dataclass, field

from .actions import ESCALATE, FINISH, NEXT_ACTION, ActionSpace, Compiled
from .util import finite, prob


def _malformed(v) -> bool:
    """Given but not a finite number (NaN, an infinity, text). A missing answer keeps upstream's reading (0)."""
    return v is not None and not finite(v)


@dataclass
class Verdict:
    action: str
    params: dict = field(default_factory=dict)
    kind: str = "run"            # run | refused | finish | escalate
    threshold: float | None = None
    confidence: float | None = None
    weakest: float | None = None
    judgments: dict = field(default_factory=dict)   # question key -> the probability it contributed

    @property
    def run(self) -> bool:
        return self.kind == "run"


class Gate:
    def __init__(self, thresholds: dict[str, float]):
        self.thresholds = dict(thresholds)

    def judge(self, answers: dict, compiled: Compiled, space: ActionSpace) -> Verdict:
        na = answers.get(NEXT_ACTION) or {}
        action, conf = str(na.get("choice") or ""), prob(na.get("confidence"))
        if action in (FINISH, ESCALATE):
            return Verdict(action, kind=action, confidence=conf, judgments={NEXT_ACTION: conf})
        if action not in space.actions or action not in compiled.feasible:
            # a decider that names something it was not offered is refused, whatever it promised
            return Verdict(action or "(none)", kind="refused", threshold=1.0, confidence=conf, weakest=0.0,
                           judgments={NEXT_ACTION: conf})
        spec = space.actions[action]
        params, judgments = {}, {NEXT_ACTION: conf}
        for pname, p in spec.params.items():
            if p.kind == "s2_text":           # System 2 writes it; System 1 was not asked
                continue
            skey = compiled.stated_keys[action].get(pname)
            if skey:
                got = (answers.get(skey) or {}).get("noul")
                stated = prob(got)
                judgments[skey] = 0.0 if _malformed(got) else max(stated, 1 - stated)   # NaN: no judgment, not a sure no
                if stated < 0.5:
                    params[pname] = p.default
                    continue
            key = compiled.param_keys[action][pname]
            params[pname], judgments[key] = read_answer(answers.get(key) or {})
        for rname in spec.requires:           # a precondition counts by its probability of yes
            rkey = f"{action}__requires__{rname}"
            judgments[rkey] = prob((answers.get(rkey) or {}).get("noul"))
        weakest = min((v for v in judgments.values() if v is not None), default=0.0)
        threshold = float(self.thresholds.get(spec.risk, 0.7))
        return Verdict(action, params, "run" if weakest >= threshold else "refused", threshold, conf, weakest, judgments)


def read_answer(answer: dict) -> tuple[object, float]:
    """(value, probability of that value) from one answer."""
    t = answer.get("type")
    if t == "choice":
        choice = answer.get("choice")
        return choice, prob((answer.get("probabilities") or {}).get(choice, answer.get("confidence")))
    if t == "noul":
        raw = answer.get("noul")
        p = prob(raw)
        return p >= 0.5, (0.0 if _malformed(raw) else max(p, 1 - p))      # NaN: no judgment, not a sure no
    if t == "score":
        probs, legend = answer.get("probabilities") or {}, answer.get("legend") or {}
        if probs:
            top = max(probs, key=lambda k: prob(probs[k]))
            return legend.get(top, top), prob(probs[top])
        return answer.get("score"), prob(answer.get("confidence"))
    return None, 0.0
