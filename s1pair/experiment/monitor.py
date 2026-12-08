"""Run monitor: the M of MAPE-K over a run (the user, 2026-12-07). After each episode it checks the trace for the
failure signatures found by hand on τ² retail, writes alerts to `<run>/monitor.jsonl`, and can stop the run early.

It reads traces only: actions, verdicts, termination reasons, errors, token counts. Never the reward or the
evaluator's outcome (those are sealed). It flags; it does not fix. Fixes are generated elsewhere (a coding agent,
System 2) and judged before use (plan §5, feedback.md §3a).

Signatures:
  repeated_call      the same action with the same parameters run 3 or more times in one episode
  provider_error     System 1's decision service failed (the message says why, e.g. a batch too large)
  s2_invalid         System 2's reply could not be used (the parse or validation error)
  near_token_limit   a state used 90% or more of `token_limit` (the decision model's request limit)
  systematic         after `min_episodes`, every episode so far ended with the same non-success reason: stop
  error_rate         after 5 episodes, 30% or more failed on a provider (e.g. a rate limit): stop
"""
from __future__ import annotations

import json
import sys
import threading
from collections import Counter
from dataclasses import asdict, dataclass
from pathlib import Path

ENDED_WELL = {"environment_terminal", "goal_reached", "finish_insisted", "s2_finished"}


@dataclass
class Alert:
    kind: str
    run_id: str
    detail: str
    stop: bool = False


class RunMonitor:
    def __init__(self, out: Path | None = None, *, min_episodes: int = 3, token_limit: int | None = None,
                 repeat_at: int = 3, echo: bool = True):
        self.out, self.min_episodes, self.token_limit, self.repeat_at, self.echo = out, min_episodes, token_limit, repeat_at, echo
        self.reasons: Counter = Counter()
        self.alerts: list[Alert] = []
        self.stopped = threading.Event()
        self._lock = threading.Lock()

    def observe(self, trace: dict) -> list[Alert]:
        rid, found = trace.get("run_id", "?"), []
        runs = Counter((s["action"], json.dumps(s.get("params") or {}, sort_keys=True, default=str))
                       for s in trace.get("steps") or [] if s.get("verdict") == "run")
        for (action, params), n in runs.items():
            if n >= self.repeat_at:
                found.append(Alert("repeated_call", rid, f"{action} {params[:80]} ran {n} times"))
        reason, err = trace.get("reason"), (trace.get("error") or "")[:300]
        if reason == "provider_error":
            found.append(Alert("provider_error", rid, err))
        if reason == "s2_invalid":
            found.append(Alert("s2_invalid", rid, err))
        if self.token_limit:
            peak = max((s.get("state_tokens") or 0 for s in trace.get("steps") or []), default=0)
            if peak >= 0.9 * self.token_limit:
                found.append(Alert("near_token_limit", rid, f"state of {peak} tokens, limit {self.token_limit}"))
        with self._lock:
            self.reasons[f"{trace.get('status')}/{reason}"] += 1
            n = sum(self.reasons.values())
            errors = sum(v for k, v in self.reasons.items() if k.endswith("/provider_error"))
            if reason == "provider_error" and n >= 5 and errors / n >= 0.3 and not self.stopped.is_set():
                found.append(Alert("error_rate", rid, f"{errors} of {n} episodes failed on the provider: {err}", stop=True))
            if n >= self.min_episodes and len(self.reasons) == 1 and reason not in ENDED_WELL:
                found.append(Alert("systematic", rid, f"all {n} episodes so far ended {trace.get('status')}/{reason}"
                                   + (f": {err}" if err else ""), stop=True))
            self.alerts.extend(found)
            if self.out is not None and found:
                with (self.out / "monitor.jsonl").open("a") as f:
                    for a in found:
                        f.write(json.dumps(asdict(a)) + "\n")
            if self.echo:
                for a in found:
                    print(f"monitor: {a.kind} ({a.run_id}): {a.detail}" + ("  -> stopping the run" if a.stop else ""),
                          file=sys.stderr)
            if any(a.stop for a in found):
                self.stopped.set()
        return found

    def summary(self) -> dict:
        return {"alerts": dict(Counter(a.kind for a in self.alerts)), "stopped_early": self.stopped.is_set()}
