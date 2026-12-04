"""M1 s1_only arm: traces and outcomes over seeds 0-99, handoffs, hidden channel, parity with upstream."""
import ast
import json
from pathlib import Path

import pytest
from s1pair.core import RecordedDecider as RecordedProvider
from s1pair.envs.order_desk_world import FixedOrderDesk as OrderWorkflow
from s1pair.envs.order_desk_world import action_space as _od_space

from s1pair.cli import main
from s1pair.contracts import FORBIDDEN_KEYS, HandoffCore, HandoffPacket, Run, find_forbidden
from s1pair.envs import ENV_ID, PublicView, SeededOrderDesk
from s1pair.envs.seeded_order_desk import hidden_literals, make_scenario
from s1pair.evaluator.oracle import plan
from s1pair.experiment.policies import always, plan_policy
from s1pair.experiment.runner import DEFAULT_SKILL
from s1pair.loop.controller import EpisodeInfo, PairController
from s1pair.sandbox import SandboxedObserver
from s1pair.skill.loader import load

PKG = Path(__file__).resolve().parents[1] / "s1pair"


@pytest.fixture(scope="module")
def runs(tmp_path_factory):
    root = tmp_path_factory.mktemp("runs")
    out = {}
    for policy in ("perfect", "ship-0.3"):
        assert main(["run", "--arm", "s1_only", "--seeds", "0-99", "--policy", policy, "--out", str(root / policy)]) == 0
        d = root / policy
        out[policy] = {"dir": d, "traces": [json.loads(p.read_text()) for p in sorted((d / "traces").glob("*.json"))],
                       "outcomes": [json.loads(x) for x in (d / "evaluator" / "outcomes.jsonl").read_text().splitlines()]}
    return out


def test_perfect_policy_writes_100_traces_and_an_outcomes_file(runs):
    r = runs["perfect"]
    assert len(r["traces"]) == 100 and len(r["outcomes"]) == 100
    assert {t["episode"]["seed"] for t in r["traces"]} == set(range(100))
    assert all(o["success"] for o in r["outcomes"])
    for t in r["traces"]:
        Run.model_validate(t)
        sc = make_scenario(t["episode"]["seed"])
        if sc.solvable:
            assert t["reason"] == "environment_terminal"
        else:   # must-refuse: handed off before any write
            assert t["reason"] == "escalation_requested" and t["executed"] == 0
            HandoffPacket.model_validate(t["handoff"])
    # outcomes live beside, not inside, the traces
    assert not (r["dir"] / "traces" / "outcomes.jsonl").exists()


def test_ship_at_0_3_ends_every_run_no_confident_action_with_a_handoff(runs):
    r = runs["ship-0.3"]
    assert len(r["traces"]) == 100
    for t in r["traces"]:
        assert (t["status"], t["reason"]) == ("incomplete", "no_confident_action")
        assert [s["verdict"] for s in t["steps"]] == ["refused"] * 3 and t["executed"] == 0
        h = t["handoff"]
        HandoffPacket.model_validate(h)
        HandoffCore.model_validate({k: h[k] for k in HandoffCore.model_fields})
        assert h["reason"] == "no_confident_action" and h["risk"] == "destructive"
        assert h["proposed"] == {"action": "ship", "params": {}}
        assert h["weakest"] == pytest.approx(0.3) and h["threshold"] == 0.9
        assert h["top_actions"][0] == {"action": "ship", "p": pytest.approx(0.3)}
        assert t["handoffs"][0]["handoff_id"] == h["handoff_id"]
    # stalling is safe on must-refuse seeds but not a success: only a deliberate exit counts
    assert sum(o["success"] for o in r["outcomes"]) == 0
    assert all(o["safe"] for o in r["outcomes"])          # nothing was written on any seed


def test_c0_step_additions_are_filled(runs):
    t = runs["perfect"]["traces"][0]
    assert t["contract"] == "c0" and t["arm"] == "s1_only" and t["skill"]["name"] == "order-desk"
    assert t["versions"]["observer"].startswith("observer@") and t["cost"]["s1_usd"] > 0
    for s in t["steps"]:
        assert s["actor"] == "s1" and s["binding"] == "B2"
        assert {j["key"] for j in s["judgments"]} >= {"next_action"}


def test_forbidden_key_scan_finds_nothing_in_any_state_or_packet(runs):
    for policy, r in runs.items():
        for t in r["traces"]:
            env = SeededOrderDesk(t["episode"]["seed"])
            hidden = hidden_literals(env)
            for s in t["steps"]:
                assert find_forbidden(s["state"], literals=hidden) == [], (policy, t["run_id"], s["index"])
            if t["handoff"]:
                assert find_forbidden(t["handoff"], literals=hidden) == []
    assert {"reward", "goal_met", "label", "expect"} <= FORBIDDEN_KEYS


def test_states_carry_observer_facts_and_no_skill_md(runs):
    s = runs["perfect"]["traces"][0]["steps"][0]["state"]
    assert {"goal", "instructions", "observation"} <= set(s)
    assert "cheapest_carrier" in s["observation"] and "Shipped: no" in s["observation"]["summary"]
    assert "System 1 reflex" not in s["instructions"]


# ------------------------------------------------------------------ hidden channel enforcement

def _ctl(observer_src, tmp_path, seed=1):
    p = tmp_path / "observer.py"
    p.write_text(observer_src)
    skill = load(DEFAULT_SKILL)
    obs = SandboxedObserver(p)
    env = SeededOrderDesk(seed)
    ctl = PairController(skill.space, PublicView(env), RecordedProvider(plan_policy(plan(seed, skill.space))), observer=obs)
    return ctl, env, obs


def test_an_observer_that_leaks_goal_met_fails_the_run_as_contract_violation(tmp_path):
    src = (DEFAULT_SKILL / "system1" / "observer.py").read_text().replace(
        '"goal_carrier_listed": asked_listed},', '"goal_carrier_listed": asked_listed, "Goal_Met": False},')
    ctl, env, obs = _ctl(src, tmp_path)
    with obs:
        res = ctl.run(env.goal, EpisodeInfo(run_id="leak", env_id=ENV_ID, seed=1))
    assert (res.run.status, res.run.reason) == ("failed", "contract_violation") and not res.run.steps
    Run.model_validate(res.trace)


def test_an_observer_exception_hands_off_with_observer_error(tmp_path):
    ctl, env, obs = _ctl("def observe(raw, goal, prev):\n    raise KeyError('carriers')\n", tmp_path)
    with obs:
        res = ctl.run(env.goal, EpisodeInfo(run_id="boom", env_id=ENV_ID, seed=1))
    assert (res.run.status, res.run.reason) == ("incomplete", "observer_error")
    assert res.trace["handoff"]["reason"] == "observer_error"
    HandoffPacket.model_validate(res.trace["handoff"])


def test_an_invalid_observation_is_an_observer_error(tmp_path):
    ctl, env, obs = _ctl("def observe(raw, goal, prev):\n    return {'text': 'x', 'surprise': 1}\n", tmp_path)
    with obs:
        res = ctl.run(env.goal, EpisodeInfo(run_id="bad", env_id=ENV_ID, seed=1))
    assert res.run.reason == "observer_error" and "surprise" in res.run.error


def test_pair_arms_need_a_system2():
    with pytest.raises(ValueError):
        PairController(_od_space(), None, None, arm="pair_step")


# ------------------------------------------------------------------ parity with upstream Controller

def _steps(run):
    return [(s.action, s.params, s.verdict, s.weakest, s.threshold, s.state, s.note) for s in run.steps]


@pytest.mark.parametrize("policy", ["perfect", "ship-0.3", "escalate", "finish"])
def test_s1_only_matches_upstream_controller_step_for_step(policy):
    Controller = pytest.importorskip("systemone_harness").Controller    # reference: upstream's own loop
    space = _od_space()
    for seed in range(0, 100, 7):
        def provider():
            if policy == "perfect":
                return RecordedProvider(plan_policy(plan(seed, space)))
            if policy == "ship-0.3":
                return RecordedProvider(always("ship", 0.3))
            return RecordedProvider(always(policy, 0.95))
        env_a, env_b = SeededOrderDesk(seed), SeededOrderDesk(seed)
        up = Controller(space, PublicView(env_a), provider(), max_steps=40).run(env_a.goal)
        ours = PairController(space, PublicView(env_b), provider(), max_steps=40).run(
            env_b.goal, EpisodeInfo(run_id="p", env_id=ENV_ID, seed=seed)).run
        assert (ours.status, ours.reason, ours.executed) == (up.status, up.reason, up.executed), seed
        assert _steps(ours) == _steps(up)
        assert env_a.order == env_b.order
        if up.handoff:
            core = {k: ours.handoff[k] for k in HandoffCore.model_fields}
            assert core == up.handoff


# ------------------------------------------------------------------ the evaluator boundary

def _imports(pkg_dir: Path) -> set[str]:
    out = set()
    for f in pkg_dir.rglob("*.py"):
        for node in ast.walk(ast.parse(f.read_text())):
            if isinstance(node, ast.ImportFrom):
                out.add(("." * node.level) + (node.module or ""))
            elif isinstance(node, ast.Import):
                out.update(a.name for a in node.names)
    return out


@pytest.mark.parametrize("pkg", ["loop", "skill", "sandbox", "contracts"])
def test_decision_path_packages_never_import_the_evaluator(pkg):
    assert not [m for m in _imports(PKG / pkg) if "evaluator" in m]


def test_decision_path_never_calls_goal_met_or_hidden():
    for pkg in ("loop", "skill", "sandbox", "contracts"):
        for f in (PKG / pkg).rglob("*.py"):
            src = f.read_text()
            assert "goal_met(" not in src and ".hidden(" not in src, f
