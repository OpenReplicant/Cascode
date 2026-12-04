"""Trace (modules.md §7): every step kept whole, distributions included."""
from __future__ import annotations

import time
from dataclasses import asdict, dataclass, field


@dataclass
class Step:
    index: int
    started_at: float
    state: dict
    state_tokens: int
    questions: dict
    answers: dict
    action: str | None
    params: dict
    action_confidence: float | None
    weakest: float | None
    threshold: float | None
    verdict: str                 # run | refused | finish | escalate
    result: dict | None
    latency_ms: int
    usage: dict
    served_model: str
    request_id: str
    note: str = ""

    def line(self) -> str:
        """The step as one history line."""
        if self.verdict == "run":
            return f"{self.action}({_params(self.params)}) -> {(self.result or {}).get('text', '')}"
        if self.verdict == "refused":
            return (f"refused {self.action}({_params(self.params)}): weakest judgment "
                    f"{self.weakest:.2f} below {self.threshold:.2f}")
        if self.verdict == "finish":
            return f"finish proposed ({self.note})" if self.note else "finish"
        return self.verdict


_STOPPED = {
    "max_steps": "Stopped at the step budget after {n} {a}.",
    "timeout": "Stopped at the time budget after {n} {a}.",
    "no_confident_action": "Stopped after {n} {a}: no action cleared the confidence threshold on the last attempts.",
    "repeated_action": "Stopped after {n} {a}: the same action on the same state was chosen twice in a row.",
    "escalation_requested": "Stopped after {n} {a}: the model asked for help.",
}
_COMPLETED = {
    "goal_reached": "Goal reached after {n} {a}.",
    "finish_insisted": "Finished after {n} {a}; the model chose to stop twice while its own goal check stayed low.",
    "environment_terminal": "The environment reached a terminal state after {n} {a}.",
}


@dataclass
class Run:
    goal: str
    status: str = "in_progress"   # in_progress | completed | incomplete | failed | cancelled
    reason: str = ""
    steps: list[Step] = field(default_factory=list)
    usage: dict = field(default_factory=lambda: {"input_tokens": 0, "output_tokens": 0})
    served_model: str = ""
    started_at: float = field(default_factory=time.time)
    finished_at: float | None = None
    artifacts: list[str] = field(default_factory=list)
    error: str | None = None
    config_version: int = 0
    handoff: dict | None = None

    @property
    def executed(self) -> int:
        return sum(s.verdict == "run" for s in self.steps)

    def summary(self) -> str:
        n = self.executed
        a = "action" if n == 1 else "actions"
        if self.status == "completed":
            return _COMPLETED.get(self.reason, "Completed after {n} {a}.").format(n=n, a=a)
        if self.status == "incomplete":
            return _STOPPED.get(self.reason, "Stopped after {n} {a} ({r}).").format(n=n, a=a, r=self.reason)
        if self.status == "cancelled":
            return f"Cancelled after {n} {a}."
        if self.status == "failed":
            return f"Failed after {n} {a}: {self.error or self.reason}"
        return f"Running, {n} {a} so far."

    def to_dict(self) -> dict:
        d = asdict(self)
        d["summary"] = self.summary() + (" A handoff is attached." if self.handoff else "")
        d["executed"] = self.executed
        return d


def _params(params: dict) -> str:
    return ", ".join(f"{k}={v!r}" for k, v in (params or {}).items())
