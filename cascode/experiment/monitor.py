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
  eval_error         the environment ended but could not score the episode (τ²: its communicate judge failed)
  harness_error      the harness itself failed on an episode (e.g. its own trace did not validate): stop

Every alert is also written as an `event.v1` line to `<run>/events.jsonl` (Morphogen's contract, PLAN 8u;
schema in Morphogen's schemas/event.v1.json): the file Morphogen's improve loop reads as its live trigger. Files
only: nothing here imports or calls Morphogen. `signature` is the alert with numbers and quoted names normalised,
so the same failure groups across episodes and runs. Events carry no reward, label or score.
"""
from __future__ import annotations

import json
import re
import sys
import threading
import time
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


SEVERITY = {"eval_error": "error", "repeated_call": "warn", "provider_error": "warn", "s2_invalid": "warn", "near_token_limit": "warn",
            "systematic": "error", "error_rate": "error", "harness_error": "error"}


def signature(kind: str, detail: str) -> str:
    """The alert's normalised form: quoted `prefix__rest` names become `prefix__*`, other quoted names `*`, a list
    becomes its distinct members, numbers become `#`. So `unknown params ['requires__confirmed', 'requires__order_ok']`
    and `unknown params ['requires__order_ok']` are one signature."""
    d = re.sub(r"'([A-Za-z0-9]+)__[^']*'", r"\1__*", detail)
    d = re.sub(r"'[^']*'", "*", d)
    d = re.sub(r"\[([^\]]*)\]", lambda m: ",".join(dict.fromkeys(x.strip() for x in m.group(1).split(","))), d)
    d = re.sub(r"\d+", "#", d)
    return f"{kind}:{' '.join(d.split())[:160]}"


class RunMonitor:
    def __init__(self, out: Path | None = None, *, min_episodes: int = 3, token_limit: int | None = None,
                 repeat_at: int = 3, echo: bool = True, context: dict | None = None):
        """`context`: the event.v1 fields that name what was running: `entity` and `cell` (Backstage refs),
        `versions`, `run`."""
        self.out, self.min_episodes, self.token_limit, self.repeat_at, self.echo = out, min_episodes, token_limit, repeat_at, echo
        self.context = {"entity": "component:cascode-harness", **(context or {})}
        self.seen: set[str] = set()
        if out is not None and (out / "events.jsonl").exists():
            self.seen = {json.loads(x)["signature"] for x in (out / "events.jsonl").read_text().splitlines() if x.strip()}
        self.reasons: Counter = Counter()
        self.alerts: list[Alert] = []
        self.stopped = threading.Event()
        self._lock = threading.Lock()

    def event(self, a: Alert) -> dict:
        sig = signature(a.kind, a.detail)
        e = {"schema": "event.v1", "at": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
             "source": "component:cascode", **{k: v for k, v in self.context.items() if v},
             "kind": a.kind, "signature": sig, "detail": f"{a.run_id}: {a.detail}"[:500],
             "severity": SEVERITY.get(a.kind, "warn"), "stop": a.stop, "first_seen": sig not in self.seen}
        self.seen.add(sig)
        return e

    def harness_error(self, run_id: str, err: BaseException) -> Alert:
        """The harness failed on an episode (not the model, not the environment): recorded, and the run stops."""
        # pydantic quotes the offending input (`input_value=...`): trace data, kept out of the event
        lines = [re.sub(r",?\s*input_value=.*?(?=, input_type=|\]|$)", "", x).strip()
                 for x in str(err).splitlines() if x.strip()]
        a = Alert("harness_error", run_id, f"{type(err).__name__}: " + " ".join(lines[1:3] or lines[:1]), stop=True)
        self._record([a])
        return a

    def observe(self, trace: dict) -> list[Alert]:
        rid, found = trace.get("run_id", "?"), []
        runs = Counter((s["action"], json.dumps(s.get("params") or {}, sort_keys=True, default=str))
                       for s in trace.get("steps") or [] if s.get("verdict") == "run")
        for (action, params), n in runs.items():
            if n >= self.repeat_at:
                found.append(Alert("repeated_call", rid, f"{action} {params[:80]} ran {n} times"))
        reason, err = trace.get("reason"), (trace.get("error") or "")[:300]
        last = ((trace.get("steps") or [{}])[-1].get("result") or {}).get("text") or ""
        if last.startswith("[harness:") and "did not score" in last:
            found.append(Alert("eval_error", rid, last.splitlines()[0]))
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
            self._record(found, locked=True)
        return found

    def _record(self, found: list[Alert], locked: bool = False) -> None:
        if not locked:
            with self._lock:
                return self._record(found, locked=True)
        self.alerts.extend(found)
        if self.out is not None and found:
            with (self.out / "monitor.jsonl").open("a") as f:
                for a in found:
                    f.write(json.dumps(asdict(a)) + "\n")
            with (self.out / "events.jsonl").open("a") as f:
                for a in found:
                    f.write(json.dumps(self.event(a)) + "\n")
        if self.echo:
            for a in found:
                print(f"monitor: {a.kind} ({a.run_id}): {a.detail}" + ("  -> stopping the run" if a.stop else ""),
                      file=sys.stderr)
        if any(a.stop for a in found):
            self.stopped.set()

    def summary(self) -> dict:
        return {"alerts": dict(Counter(a.kind for a in self.alerts)), "stopped_early": self.stopped.is_set()}
