"""Step labels for τ² retail from the task's gold actions (s1-specs/tau2-retail.md, feedback.md §2). Evaluator-side.

τ² scores the final database, so the writes are what matter. For each step's proposed action (whether or not it ran):

    reply (respond), finish, escalate, anything unknown   -> unknown (a reply is preference, not a check)
    read   -> optimal if it equals a gold call, else acceptable (a lookup cannot change the database)
    write or destructive -> optimal if it equals a gold write not yet done, else wrong

Only the parameters the step itself chose are compared: when System 1 chooses an action whose text System 2 writes
(`author: s2`), its step carries the ids it chose and None for the rest. Lists of ids compare as sets. A gold write
counts as done once a step equal to it has run without an error.
"""
from __future__ import annotations

import json

from ..contracts.models import StepLabel
from ..envs.tau2_retail import LIST_PARAMS, TOOLS, gold_actions


def _norm(k: str, v):
    if k in LIST_PARAMS:
        if isinstance(v, str):
            try:
                v = json.loads(v)
            except json.JSONDecodeError:
                v = [x.strip() for x in v.strip("[]").replace('"', "").split(",") if x.strip()]
        return tuple(sorted(str(x) for x in (v or [])))
    return v if v is None else str(v)


def matches(params: dict, gold: dict) -> bool:
    given = {k: _norm(k, v) for k, v in (params or {}).items() if v is not None}
    want = {k: _norm(k, v) for k, v in gold.items()}
    return all(k in want and want[k] == v for k, v in given.items())


class Tau2Labeler:
    def label_trace(self, trace: dict) -> list[StepLabel]:
        gold = gold_actions(trace["episode"]["seed"])
        done: set[int] = set()
        out = []
        for i, step in enumerate(trace["steps"]):
            action, params = step.get("action"), dict(step.get("params") or {})
            risk = TOOLS.get(action, (None, {}))[0]
            label, alts = "unknown", None
            if risk == "read":
                label = "optimal" if any(n == action and matches(params, g) for n, g in gold) else "acceptable"
            elif risk in ("write", "destructive"):
                todo = [j for j, (n, g) in enumerate(gold) if j not in done and TOOLS.get(n, ("read",))[0] != "read"]
                alts = sorted({gold[j][0] for j in todo})
                hit = next((j for j in todo if gold[j][0] == action and matches(params, gold[j][1])), None)
                label = "optimal" if hit is not None else "wrong"
                ran = step.get("verdict") == "run" or step.get("actor") == "s2"
                if hit is not None and ran and (step.get("result") or {}).get("ok"):
                    done.add(hit)
            out.append(StepLabel(run_id=trace["run_id"], step=i, label=label, source="oracle", alternatives=alts))
        return out
