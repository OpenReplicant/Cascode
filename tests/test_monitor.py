"""The run monitor (experiment/monitor.py): signatures from traces only, and an early stop on systematic failure."""
import json

from s1pair.experiment.monitor import RunMonitor
from s1pair.experiment.runner import run_arm


def trace(rid, reason, status="incomplete", steps=(), error=None):
    return {"run_id": rid, "status": status, "reason": reason, "error": error, "steps": list(steps)}


def test_signatures():
    m = RunMonitor(echo=False)
    lookup = {"action": "get_order_details", "params": {"order_id": "#W1"}, "verdict": "run", "state_tokens": 10}
    assert [a.kind for a in m.observe(trace("a", "max_steps", steps=[lookup] * 3))] == ["repeated_call"]
    assert [a.kind for a in m.observe(trace("b", "provider_error", "failed", error="HTTP 500"))] == ["provider_error"]
    assert not m.stopped.is_set()


def test_the_same_failure_three_times_stops_the_run():
    m = RunMonitor(echo=False)
    for rid in "abc":
        found = m.observe(trace(rid, "handoff_budget"))
    assert found[-1].kind == "systematic" and m.stopped.is_set()


def test_success_is_never_systematic():
    m = RunMonitor(echo=False)
    for rid in "abcd":
        m.observe(trace(rid, "environment_terminal", "completed"))
    assert not m.stopped.is_set()


def test_runner_stops_early_and_says_so(tmp_path):
    s = run_arm("s1_only", list(range(8)), tmp_path / "r", policy="ship-0.3", stop_early=True)
    assert s["monitor"]["stopped_early"] and s["monitor"]["skipped"] == 8 - s["episodes"]
    assert (tmp_path / "r" / "monitor.jsonl").exists()


def test_provider_errors_mixed_with_successes_still_stop_the_run():
    m = RunMonitor(echo=False)
    for rid, reason in zip("abcde", ["environment_terminal", "provider_error", "environment_terminal",
                                     "provider_error", "provider_error"]):
        m.observe(trace(rid, reason, "failed" if reason == "provider_error" else "completed", error="HTTP 429"))
    assert m.stopped.is_set() and m.alerts[-1].kind == "error_rate"
