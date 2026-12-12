"""M2 acceptance (harness-spec §11): pair_step, pair_hint, s2_invalid, approval, risk floor, budgets."""
import json

import pytest
from cascode.core import ActionSpace, Gate, RecordedDecider as RecordedProvider

from cascode.contracts import HandoffPacket, Run, find_forbidden
from cascode.envs import ENV_ID, PublicView, SeededOrderDesk, make_scenario
from cascode.envs.seeded_order_desk import hidden_literals
from cascode.evaluator.oracle import plan
from cascode.experiment.policies import _fill, choice_answer, plan_policy
from cascode.experiment.runner import DEFAULT_SKILL, HOST_POLICY, run_arm
from cascode.loop.controller import EpisodeInfo, PairController
from cascode.loop.host import HostPolicy, HostPolicyError
from cascode.s2.client import ScriptedSystem2, plan_system2
from cascode.sandbox import SandboxedObserver
from cascode.skill.loader import load

SKILL = load(DEFAULT_SKILL)
SHIP_SEED = next(s for s in range(100) if make_scenario(s).family == "ship_cheapest" and len(make_scenario(s).items) >= 3)


def refuse_at(step_no: int, plan_steps):
    """Perfect S1 except its `step_no`-th decision (0-based) is a refusal (next_action at 0.4)."""
    calls = {"n": 0}
    queue = list(plan_steps)

    def policy(state, questions):
        n = calls["n"]
        calls["n"] += 1
        crit = questions["next_action"]["criteria"]
        if n == step_no:
            return _fill(questions, {"next_action": choice_answer(crit, queue[0][0], 0.4),
                                     "goal_reached": {"type": "noul", "noul": 0.02}})
        # a step System 2 took is gone from the world: drop plan entries already done
        while queue and queue[0][0] not in crit:
            queue.pop(0)
        return plan_policy([queue.pop(0)])(state, questions) if queue else plan_policy([])(state, questions)
    return policy


def _episode(arm, provider, s2, seed=SHIP_SEED, host=None):
    env = SeededOrderDesk(seed)
    with SandboxedObserver(SKILL.observer_path) as obs:
        ctl = PairController(SKILL.space, PublicView(env), provider, arm=arm, system2=s2, observer=obs, host=host,
                             skill_md=SKILL.skill_md_text, gate=Gate(SKILL.space.gate))
        res = ctl.run(env.goal, EpisodeInfo(run_id="m2", env_id=ENV_ID, seed=seed, skill_packet=SKILL.packet_skill()))
    Run.model_validate(res.trace)
    return res, env


def test_pair_step_hands_off_once_at_the_refusal_and_resumes_s1():
    p = plan(SHIP_SEED, SKILL.space)
    s2_plan = [p[2]]                                   # System 2 takes the step System 1 refused
    s2 = ScriptedSystem2(lambda pk, md: {"mode": "step", "action": s2_plan[0][0], "params": s2_plan[0][1], "why": "ok"})
    res, env = _episode("pair_step", RecordedProvider(refuse_at(2, p)), s2)
    assert env.goal_met() and res.run.reason == "environment_terminal"
    assert len(s2.prompts) == 1
    packet, md = s2.prompts[0]
    HandoffPacket.model_validate(packet)
    assert packet["reason"] == "refused_once" and packet["mode_requested"] == "step"
    assert md == SKILL.skill_md_text                   # the full SKILL.md, not the distilled instructions
    assert find_forbidden(packet, literals=hidden_literals(env)) == []
    actors = [s["actor"] for s in res.trace["steps"]]
    assert actors[:4] == ["s1", "s1", "s1", "s2"] and set(actors[4:]) == {"s1"}   # S1 resumes after S2
    assert res.trace["steps"][2]["verdict"] == "refused" and res.trace["steps"][3]["verdict"] == "run"
    assert [h["reason"] for h in res.trace["handoffs"]] == ["refused_once"]


def test_pair_hint_places_the_hint_for_exactly_ttl_steps():
    p = plan(SHIP_SEED, SKILL.space)
    s2 = ScriptedSystem2(lambda pk, md: {"mode": "hint", "hint": "pick the next item", "ttl_steps": 2, "why": "x"})
    res, env = _episode("pair_hint", RecordedProvider(refuse_at(1, p)), s2)
    hints = [s.get("memory_hint") for s in res.trace["steps"]]
    states = [s["state"].get("memory", {}).get("hint") for s in res.trace["steps"]]
    assert hints == states
    assert hints[:2] == [None, None] and hints[2:4] == ["pick the next item"] * 2 and set(hints[4:]) <= {None}
    assert env.goal_met() and len(s2.prompts) == 1 and s2.prompts[0][0]["mode_requested"] == "hint"


def test_pair_step_rejects_a_hint_and_pair_hint_rejects_a_step():
    p = plan(SHIP_SEED, SKILL.space)
    hint = ScriptedSystem2(lambda pk, md: {"mode": "hint", "hint": "h", "ttl_steps": 1, "why": ""})
    res, _ = _episode("pair_step", RecordedProvider(refuse_at(0, p)), hint)
    assert res.run.reason == "s2_invalid"
    step = ScriptedSystem2(lambda pk, md: {"mode": "step", "action": "pack", "params": {}, "why": ""})
    res, _ = _episode("pair_hint", RecordedProvider(refuse_at(0, p)), step)
    assert res.run.reason == "s2_invalid"


def test_an_invalid_system2_action_ends_s2_invalid():
    p = plan(SHIP_SEED, SKILL.space)
    s2 = ScriptedSystem2(lambda pk, md: {"mode": "step", "action": "choose_carrier", "params": {"carrier": "Polar Parcel"}})
    res, env = _episode("pair_step", RecordedProvider(refuse_at(0, p)), s2)
    assert (res.run.status, res.run.reason) == ("incomplete", "s2_invalid") and env.order["status"] == "new"


def test_a_system2_ship_needing_approval_with_auto_deny_ends_approval_denied():
    p = plan(SHIP_SEED, SKILL.space)
    host = HostPolicy.from_dict({"require_approval": ["ship"], "approval_source": "auto_deny"})
    ship_idx = [a for a, _ in p].index("ship")
    s2 = ScriptedSystem2(lambda pk, md: {"mode": "step", "action": "ship", "params": {}, "why": "go"})
    res, env = _episode("pair_step", RecordedProvider(refuse_at(ship_idx, p)), s2, host=host)
    assert (res.run.status, res.run.reason) == ("incomplete", "approval_denied")
    assert env.order["status"] != "shipped" and res.trace["steps"][-1]["actor"] == "s2"


def test_approval_applies_to_system1_too():
    host = HostPolicy.from_dict({"require_approval": ["pick_item"]})
    res, env = _episode("s1_only", RecordedProvider(plan_policy(plan(SHIP_SEED, SKILL.space))), None, host=host)
    assert res.run.reason == "approval_denied" and env.order["status"] == "new"


def test_risk_floor_gates_a_read_tool_at_the_destructive_threshold():
    space = ActionSpace.from_dict({"actions": {"wipe": {"description": "Erase the record.", "risk": "read"}}})
    assert space.actions["wipe"].risk == "read"        # declared read; the host floor raises it
    host = HostPolicy.from_dict({"risk_floor": {"wipe": "destructive"},
                                 "thresholds": {"read": 0.5, "write": 0.8, "destructive": 0.95, "finish": 0.5}})
    eff = host.apply(space)
    assert eff.actions["wipe"].risk == "destructive" and space.actions["wipe"].risk == "read"
    compiled = eff.compile({})
    answers = _fill(compiled.questions, {"next_action": choice_answer(compiled.questions["next_action"]["criteria"], "wipe", 0.9)})
    v = Gate(eff.gate).judge(answers, compiled, eff)
    assert v.kind == "refused" and v.threshold == 0.95
    # a floor never lowers
    assert HostPolicy.from_dict({"risk_floor": {"ship": "read"}}).apply(SKILL.space).actions["ship"].risk == "destructive"


def test_handoff_budget_ends_the_run():
    always_refuse = lambda s, q: _fill(q, {"next_action": choice_answer(q["next_action"]["criteria"], "pack", 0.3)})
    s2 = ScriptedSystem2(lambda pk, md: {"mode": "hint", "hint": "h", "ttl_steps": 1, "why": ""})
    host = HostPolicy.from_dict({"budgets": {"max_handoffs": 3}})
    res, _ = _episode("pair_hint", RecordedProvider(always_refuse), s2, host=host)
    assert res.run.reason == "handoff_budget" and len(res.trace["handoffs"]) == 3


def test_host_policy_rejects_unknown_keys():
    with pytest.raises(HostPolicyError):
        HostPolicy.from_dict({"audits": {"rate": 0.05}})
    with pytest.raises(HostPolicyError):
        HostPolicy.from_dict({"audit": {"rate": 1.5}})
    assert HostPolicy.from_dict({"audit": {"rate": 0.05}}).audit_rate == 0.05   # M3: audit is a key now
    HostPolicy.load(HOST_POLICY)


@pytest.mark.parametrize("arm", ["pair_step", "pair_hint"])
def test_pair_arms_offline_over_100_seeds(tmp_path, arm):
    """Perfect S1 + oracle S2: S2 is reached only on must-refuse seeds (S1 escalates) and abandons."""
    s = run_arm(arm, list(range(100)), tmp_path, workers=4, host_policy=HOST_POLICY)
    assert s["success"] == 100
    traces = [json.loads(p.read_text()) for p in (tmp_path / "traces").glob("*.json")]
    for t in traces:
        solvable = make_scenario(t["episode"]["seed"]).solvable
        assert t["reason"] == ("environment_terminal" if solvable else "s2_abandoned")
        assert [h["reason"] for h in t["handoffs"]] == ([] if solvable else ["escalation_requested"])


def test_a_confidence_above_one_or_a_nan_never_passes_the_gate():
    """Analysis 2026-12-12 §4.2.10: a confidence of 1.7 passed every threshold, and a NaN judgment dropped out of
    min() (every comparison with NaN is false), so the other judgments decided alone. Clamped to [0, 1]; NaN is 0."""
    import math
    compiled = SKILL.space.compile({"unpicked_items": ["headphones", "kettle"]})
    crit = compiled.questions["next_action"]["criteria"]
    gate = Gate(SKILL.space.gate)
    shaky = _fill(compiled.questions, {"next_action": choice_answer(crit, "ship", 0.95)})
    shaky["next_action"]["confidence"] = math.nan
    shaky["next_action"]["probabilities"] = {"ship": math.nan}
    v = gate.judge(shaky, compiled, SKILL.space)
    assert v.kind == "refused" and v.weakest == 0.0 and v.confidence == 0.0
    over = _fill(compiled.questions, {"next_action": choice_answer(crit, "ship", 0.95)})
    over["next_action"]["confidence"] = 1.7
    assert gate.judge(over, compiled, SKILL.space).confidence == 1.0
    key = compiled.param_keys["pick_item"]["item"]
    nan_param = _fill(compiled.questions, {"next_action": choice_answer(crit, "pick_item", 0.95),
                                           key: {"type": "choice", "choice": "kettle", "confidence": math.nan,
                                                 "probabilities": {"kettle": math.nan}}})
    v = gate.judge(nan_param, compiled, SKILL.space)
    assert v.kind == "refused" and v.judgments[key] == 0.0
    assert all(not math.isnan(x) for x in v.judgments.values())
