"""Recorded System 1 policies (binding B2) for offline runs. Each is `(state, questions) -> answers`
for upstream `RecordedProvider`. Choice answers put probability on every criterion and sum to 1
(contracts §2.2 binding requirements)."""
from __future__ import annotations

from typing import Callable

Policy = Callable[[dict, dict], dict]


def choice_answer(criteria: dict, pick: str, p: float) -> dict:
    keys = list(criteria)
    rest = (1.0 - p) / (len(keys) - 1) if len(keys) > 1 else 0.0
    probs = {k: (p if k == pick else rest) for k in keys}
    if len(keys) == 1:
        probs[pick] = 1.0
    return {"type": "choice", "choice": pick, "probabilities": probs, "confidence": probs[pick]}


def _fill(questions: dict, answers: dict) -> dict:
    for k, q in questions.items():
        if k in answers:
            continue
        if q["type"] == "choice":
            answers[k] = choice_answer(q["criteria"], next(iter(q["criteria"])), 1.0 / len(q["criteria"]))
        elif q["type"] == "noul":
            answers[k] = {"type": "noul", "noul": 0.5}
        else:
            levels = q["criteria"]
            answers[k] = {"type": "score", "score": 0, "probabilities": {str(i): 1 / len(levels) for i in range(len(levels))},
                          "legend": {str(i): lv for i, lv in enumerate(levels)}, "confidence": 1 / len(levels)}
    return answers


def plan_policy(plan: list[tuple[str, dict]] | None, p: float = 0.97) -> Policy:
    """Replays a plan (from the oracle) as confident answers; no plan -> escalate at once."""
    queue = list(plan) if plan is not None else None

    def policy(state: dict, questions: dict) -> dict:
        crit = questions["next_action"]["criteria"]
        if queue is None:
            return _fill(questions, {"next_action": choice_answer(crit, "escalate", p),
                                     "goal_reached": {"type": "noul", "noul": 0.02}})
        if not queue:
            return _fill(questions, {"next_action": choice_answer(crit, "finish", p),
                                     "goal_reached": {"type": "noul", "noul": 0.98}})
        action, params = queue.pop(0)
        a = {"next_action": choice_answer(crit, action, p), "goal_reached": {"type": "noul", "noul": 0.02}}
        for pname, value in params.items():
            key = f"{action}__{pname}"
            a[key] = choice_answer(questions[key]["criteria"], value, p)
        return _fill(questions, a)

    return policy


def always(action: str, p: float) -> Policy:
    """`always("ship", 0.3)`: the recorded "always ship at 0.3" policy of harness-spec M1."""
    def policy(state: dict, questions: dict) -> dict:
        return _fill(questions, {"next_action": choice_answer(questions["next_action"]["criteria"], action, p),
                                 "goal_reached": {"type": "noul", "noul": 0.02}})
    return policy
