"""c0 contracts: an unmodified upstream trace validates; an upstream handoff validates as the packet
core; the committed JSON Schemas match the models."""
import json

import pytest
from pydantic import ValidationError

up = pytest.importorskip("systemone_harness")   # reference: traces made by upstream's own loop (modules.md §0)
from systemone_harness import (Controller, Environment, Observation, RecordedProvider, ScriptProvider)  # noqa: E402
from systemone_harness.envs import OrderWorkflow  # noqa: E402

from s1pair.contracts import HandoffCore, HandoffPacket, Run, find_forbidden
from s1pair.contracts.export import schemas
from upstream_policy import choice, fill, perfect


def _space():
    return OrderWorkflow.action_space()


class _Broken(Environment):
    def observe(self):
        return Observation(text="fine", candidates={"unpicked_items": ["a"], "carriers": ["post"]})

    def execute(self, action, params):
        raise RuntimeError("the shelf collapsed")


class _Realtime(OrderWorkflow):
    def observe(self):
        o = super().observe()
        o.realtime = True
        return o


def _upstream_runs():
    """One upstream run per reachable terminal reason, each made by the unmodified Controller."""
    out = {}
    env = OrderWorkflow("ship_cheapest")
    out["environment_terminal"] = Controller(_space(), env, RecordedProvider(perfect)).run(env.goal)
    env = OrderWorkflow("cancel_fraud")
    sure = lambda s, q: fill(q, {"next_action": choice(q, "next_action", "finish"), "goal_reached": {"type": "noul", "noul": 0.9}})
    out["goal_reached"] = Controller(_space(), env, RecordedProvider(sure)).run(env.goal)
    insist = lambda s, q: fill(q, {"next_action": choice(q, "next_action", "finish"), "goal_reached": {"type": "noul", "noul": 0.1}})
    out["finish_insisted"] = Controller(_space(), OrderWorkflow("cancel_fraud"), RecordedProvider(insist)).run(env.goal)
    shaky = lambda s, q: fill(q, {"next_action": choice(q, "next_action", "cancel_order", 0.6),
                                  "cancel_order__reason": choice(q, "cancel_order__reason", "fraud", 0.9)})
    out["no_confident_action"] = Controller(_space(), OrderWorkflow("cancel_fraud"), RecordedProvider(shaky)).run(env.goal)
    esc = lambda s, q: fill(q, {"next_action": choice(q, "next_action", "escalate")})
    out["escalation_requested"] = Controller(_space(), OrderWorkflow("cancel_fraud"), RecordedProvider(esc)).run(env.goal)
    pack = lambda s, q: fill(q, {"next_action": choice(q, "next_action", "pack")})
    out["repeated_action"] = Controller(_space(), OrderWorkflow("ship_cheapest"), RecordedProvider(pack)).run("ship")
    out["max_steps"] = Controller(_space(), OrderWorkflow("ship_cheapest"), RecordedProvider(perfect), max_steps=2).run("ship")
    out["environment_error"] = Controller(_space(), _Broken(), RecordedProvider(perfect)).run("ship")
    out["provider_error"] = Controller(_space(), OrderWorkflow("ship_cheapest"), RecordedProvider([])).run("ship")
    ctl = Controller(_space(), OrderWorkflow("ship_cheapest"), RecordedProvider(perfect))
    ctl.cancel()
    out["cancelled"] = ctl.run("ship")
    # one-item order: pick_item__item compiles to a 1-key choice
    env = OrderWorkflow("ship_fastest_gift")
    out["script_one_item"] = Controller(_space(), env, ScriptProvider(
        ["add_note(note=gift)", "pick_item(item=scarf)", "pack", "choose_carrier(carrier=express)", "ship"])).run(env.goal)
    out["realtime"] = Controller(_space(), _Realtime("cancel_fraud"), RecordedProvider(shaky), max_steps=4).run("x")
    return out


RUNS = _upstream_runs()


@pytest.mark.parametrize("name", sorted(RUNS))
def test_unmodified_upstream_run_validates_against_c0(name, tmp_path):
    run = RUNS[name]
    d = run.to_dict()
    Run.model_validate(d)
    # the file form the controller writes (json.dump with default=str) validates too
    p = tmp_path / "t.json"
    p.write_text(json.dumps(d, indent=1, default=str))
    Run.model_validate(json.loads(p.read_text()))
    assert set(d) <= set(Run.model_fields)


def test_every_upstream_terminal_reason_is_covered():
    reasons = {r.reason for r in RUNS.values()}
    assert {"environment_terminal", "goal_reached", "finish_insisted", "no_confident_action", "escalation_requested",
            "repeated_action", "max_steps", "environment_error", "provider_error", "cancelled"} <= reasons


@pytest.mark.parametrize("name", ["no_confident_action", "escalation_requested"])
def test_upstream_handoff_validates_as_packet_core(name):
    h = RUNS[name].to_dict()["handoff"]
    assert h is not None
    core = HandoffCore.model_validate(h)
    assert set(h) == set(HandoffCore.model_fields)            # exactly the eight [E] keys
    assert set(HandoffCore.model_fields) <= set(HandoffPacket.model_fields)
    with pytest.raises(ValidationError):                      # the full packet needs the additions
        HandoffPacket.model_validate(h)
    if name == "escalation_requested":
        assert core.risk is None and core.weakest is None     # contracts §3.1


def test_a_one_candidate_choice_is_valid_c0():
    q = RUNS["script_one_item"].to_dict()["steps"][1]["questions"]["pick_item__item"]
    assert list(q["criteria"]) == ["scarf"]


def test_run_rejects_unknown_fields_and_reasons():
    d = RUNS["environment_terminal"].to_dict()
    with pytest.raises(ValidationError):
        Run.model_validate({**d, "rewardz": 1})
    with pytest.raises(ValidationError):
        Run.model_validate({**d, "reason": "made_up"})


def test_committed_json_schemas_match_the_models():
    from pathlib import Path
    root = Path(__file__).resolve().parents[1] / "schemas" / "c0"
    for name, text in schemas().items():
        assert (root / name).read_text() == text, f"{name} is stale: run python -m s1pair.contracts.export"


def test_forbidden_key_scan_is_case_insensitive_and_deep():
    assert find_forbidden({"a": [{"Goal_Met": True}]}) == ["$.a[0].Goal_Met"]
    assert find_forbidden({"observation": {"summary": "fine"}}) == []
    assert find_forbidden({"x": "family=must_refuse_x"}, literals=["must_refuse_x"])
