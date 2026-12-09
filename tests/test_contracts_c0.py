"""c0 contracts: a trace from our own loop validates for every terminal reason; its handoff validates as the
packet core; the committed JSON Schemas match the models. (Ported from upstream's controller, modules.md §0 item 7.)"""
import json

import pytest
from pydantic import ValidationError

from cascode.core import Environment, Observation
from cascode.core import RecordedDecider as RecordedProvider
from cascode.envs.order_desk_world import FixedOrderDesk as OrderWorkflow
from cascode.envs.order_desk_world import action_space
from cascode.loop.controller import EpisodeInfo, PairController

from cascode.contracts import HandoffCore, HandoffPacket, Run, find_forbidden
from cascode.contracts.export import schemas
from upstream_policy import choice, fill, perfect


def _space():
    return action_space()


class Controller:
    """Our s1_only loop, shaped like upstream's call so the cases below read the same."""
    def __init__(self, space, env, provider, max_steps=40):
        self.c = PairController(space, env, provider, max_steps=max_steps)

    def run(self, goal):
        return self.c.run(goal, EpisodeInfo(run_id="c0", env_id="order-desk", seed=0)).run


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
    # one-item order: pick_item__item compiles to a 1-key choice
    env = OrderWorkflow("ship_fastest_gift")
    out["script_one_item"] = Controller(_space(), env, RecordedProvider(perfect)).run(env.goal)
    out["realtime"] = Controller(_space(), _Realtime("cancel_fraud"), RecordedProvider(shaky), max_steps=4).run("x")
    return out


RUNS = _upstream_runs()


@pytest.mark.parametrize("name", sorted(RUNS))
def test_our_run_validates_against_c0(name, tmp_path):
    run = RUNS[name]
    d = run.to_dict()
    Run.model_validate(d)
    # the file form the controller writes (json.dump with default=str) validates too
    p = tmp_path / "t.json"
    p.write_text(json.dumps(d, indent=1, default=str))
    Run.model_validate(json.loads(p.read_text()))
    assert set(d) <= set(Run.model_fields)


def test_every_terminal_reason_is_covered():
    reasons = {r.reason for r in RUNS.values()}
    assert {"environment_terminal", "goal_reached", "finish_insisted", "no_confident_action", "escalation_requested",
            "repeated_action", "max_steps", "environment_error", "provider_error"} <= reasons


@pytest.mark.parametrize("name", ["no_confident_action", "escalation_requested"])
def test_handoff_validates_as_packet_with_its_core(name):
    h = RUNS[name].to_dict()["handoff"]
    assert h is not None
    HandoffPacket.model_validate(h)                           # our loop writes the full packet
    core = HandoffCore.model_validate({k: h[k] for k in HandoffCore.model_fields})
    assert set(HandoffCore.model_fields) <= set(HandoffPacket.model_fields)
    with pytest.raises(ValidationError):                      # the core alone is not a packet
        HandoffPacket.model_validate(core.model_dump())
    if name == "escalation_requested":
        assert core.risk is None and core.weakest is None     # contracts §3.1


def test_a_one_candidate_choice_is_valid_c0():
    qs = [s["questions"]["pick_item__item"] for s in RUNS["script_one_item"].to_dict()["steps"]
          if "pick_item__item" in s["questions"]]
    assert qs and list(qs[0]["criteria"]) == ["scarf"]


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
        assert (root / name).read_text() == text, f"{name} is stale: run python -m cascode.contracts.export"


def test_forbidden_key_scan_is_case_insensitive_and_deep():
    assert find_forbidden({"a": [{"Goal_Met": True}]}) == ["$.a[0].Goal_Met"]
    assert find_forbidden({"observation": {"summary": "fine"}}) == []
    assert find_forbidden({"x": "family=must_refuse_x"}, literals=["must_refuse_x"])
