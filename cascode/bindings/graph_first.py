"""Graph first (plan §2c "questions become queries"; skill-graph.md): a chosen action's preconditions are asked of a
graphboard map before any model. The map holds the stable rules as registered queries; the environment sends this
step's certain facts with the request (graphboard's per-request `facts`, never stored). A question the graph cannot
answer is left out by graphboard and goes to the wrapped decider.

Only certain facts are sent (tool results, through the environment's `facts()`), never beliefs from the customer's
words, and never reward, labels or gold. Answers taken from the graph carry `"source": "graph"` in the trace.

Order of asking: the wrapped decider (lazy) answers the next action and its parameters; then the chosen action's
`__requires__` questions go to the graph, with the chosen parameter values bound by name; what is left goes to the
decider. Each registered rule carries a `known` guard: if a fact it reads is missing, graphboard leaves the question
out (it goes to the decider) instead of answering no.

A `confirmed` precondition the graph left is answered yes by rule (`"source": "rule"`) when the environment says the
customer's latest message is a plain yes to a confirmation request (`customer_said_yes`, envs/tau2_confirm.py); the
rule never answers no, so anything else still goes to the decider.
"""
from __future__ import annotations

import time

import httpx

from ..core import Decision
from ..core.decider import DeciderError

REQUIRES = "__requires__"


class GraphFirst:
    binding = "B1+graph"

    def __init__(self, inner, url: str, *, timeout: float = 10.0, client: httpx.Client | None = None):
        self.inner, self.url = inner, url.rstrip("/")
        self.model = getattr(inner, "model", "")
        self.facts: dict | None = None            # set by the controller each step (env.facts())
        self._client = client or httpx.Client(timeout=timeout)
        self.graph_answers = 0
        self.customer_yes = False                 # set by the controller each step (env.customer_said_yes())
        self.rule_answers = 0

    def decide(self, state, questions: dict) -> Decision:
        req = {k: q for k, q in questions.items() if REQUIRES in k}
        first = self.inner.decide(state, {k: q for k, q in questions.items() if k not in req})
        choice = (first.answers.get("next_action") or {}).get("choice")
        mine = {k: q for k, q in req.items() if k.startswith(f"{choice}{REQUIRES}")}
        if not mine:
            return first
        params = {}
        for k, a in first.answers.items():
            if k.startswith(f"{choice}__") and REQUIRES not in k and isinstance(a, dict) and "choice" in a:
                params[k[len(choice) + 2:]] = a["choice"]
        t0 = time.time()
        try:
            r = self._client.post(f"{self.url}/v1/systemone", json={
                "model": "graph", "state": {**params, "facts": self.facts or {"nodes": [], "edges": []}},
                "questions": mine})
            r.raise_for_status()
            got = {k: dict(v, source="graph") for k, v in (r.json().get("answers") or {}).items() if k in mine}
        except (httpx.HTTPError, ValueError) as exc:
            raise DeciderError(f"graph: {exc}") from exc
        self.graph_answers += len(got)
        answers, latency = dict(first.answers), first.latency_ms + int((time.time() - t0) * 1000)
        answers.update(got)
        rest = {k: q for k, q in mine.items() if k not in got}
        if self.customer_yes:
            ruled = {k: {"type": "noul", "noul": 1.0, "source": "rule"} for k in rest if k.endswith(f"{REQUIRES}confirmed")}
            answers.update(ruled)
            self.rule_answers += len(ruled)
            rest = {k: q for k, q in rest.items() if k not in ruled}
        usage = dict(first.usage)
        if rest:
            more = self.inner.decide(state, rest)
            answers.update(more.answers)
            latency += more.latency_ms
        raw = dict(first.raw, graph=sorted(got))
        return Decision(answers=answers, usage=usage, model=first.model, request_id=first.request_id,
                        latency_ms=latency, raw=raw)
