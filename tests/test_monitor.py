"""The run monitor (experiment/monitor.py): signatures from traces only, and an early stop on systematic failure."""
import json

from cascode.experiment.monitor import RunMonitor
from cascode.experiment.runner import run_arm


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


# --- event.v1 (Morphogen's live trigger, PLAN 8u): the two bugs of 2026-12-08 (tau2-retail Changes 17) replayed

EVENT_REQUIRED = ("schema", "at", "source", "entity", "signature", "kind", "severity")
EVENT_FIELDS = set(EVENT_REQUIRED) | {"cell", "versions", "run", "detail", "stop", "first_seen"}


def _events(path):
    return [json.loads(x) for x in (path / "events.jsonl").read_text().splitlines()]


def test_the_two_bugs_of_2026_12_08_become_events(tmp_path):
    import pytest
    from cascode.contracts.models import Run as C0Run
    m = RunMonitor(tmp_path, echo=False, context={"entity": "component:tau2-retail-skill", "cell": "tau2-retail-skill"})
    # (b) System 2 read precondition keys as parameters
    for rid, keys in (("a", "['requires__confirmed', 'requires__order_ok']"), ("b", "['requires__confirmed']")):
        m.observe(trace(rid, "s2_invalid", "failed",
                        error=f"unknown params {keys} for exchange_delivered_order_items"))
    # (a) the harness's own trace failed its contract
    with pytest.raises(Exception) as e:
        C0Run.model_validate({"run_id": "c"})
    m.harness_error("c", e.value)
    evs = _events(tmp_path)
    for ev in evs:
        assert set(ev) <= EVENT_FIELDS and all(ev.get(k) for k in EVENT_REQUIRED)
        assert not {"reward", "goal_met", "labels", "score"} & set(ev)
    assert evs[0]["signature"] == evs[1]["signature"] == \
        "s2_invalid:unknown params requires__* for exchange_delivered_order_items"
    assert [ev["first_seen"] for ev in evs] == [True, False, True]
    assert evs[2]["kind"] == "harness_error" and evs[2]["severity"] == "error" and evs[2]["stop"]
    assert m.stopped.is_set()
    # a second monitor on the same run directory knows the signatures already seen
    m2 = RunMonitor(tmp_path, echo=False)
    m2.observe(trace("d", "s2_invalid", "failed", error="unknown params ['requires__x'] for exchange_delivered_order_items"))
    assert _events(tmp_path)[-1]["first_seen"] is False


def test_runner_names_the_skill_cell_in_its_events(tmp_path):
    run_arm("s1_only", list(range(8)), tmp_path / "r", policy="ship-0.3", stop_early=True)
    ev = _events(tmp_path / "r")[0]
    assert ev["cell"].endswith("-skill") and ev["entity"] == f"component:{ev['cell']}"
    assert ev["versions"]["skill"] and ev["run"] == str(tmp_path / "r")


def test_a_harness_error_event_holds_no_input_values(tmp_path):
    from cascode.contracts.models import Run as C0Run
    m = RunMonitor(tmp_path, echo=False)
    try:
        C0Run.model_validate({"run_id": "secret-value-xyz"})
    except Exception as e:
        m.harness_error("c", e)
    assert "input_value" not in _events(tmp_path)[0]["detail"] and "secret-value" not in _events(tmp_path)[0]["detail"]


def test_an_unscored_episode_is_an_error_event(tmp_path):
    m = RunMonitor(tmp_path, echo=False)
    step = {"action": "respond", "params": {}, "verdict": "run",
            "result": {"text": "[harness: τ² did not score this episode]\nuser: bye ###STOP###"}}
    assert [a.kind for a in m.observe(trace("a", "environment_terminal", "completed", steps=[step]))] == ["eval_error"]
    assert _events(tmp_path)[0]["severity"] == "error"
