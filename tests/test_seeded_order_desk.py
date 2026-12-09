"""SeededOrderDesk: deterministic, oracle-complete on solvable seeds, hidden facts stay hidden."""
import json
from collections import Counter

import pytest
from cascode.core import RecordedDecider as RecordedProvider
from cascode.envs.order_desk_world import action_space as _od_space
from cascode.loop.controller import EpisodeInfo, PairController

from cascode.contracts import find_forbidden
from cascode.envs import PublicView, SeededOrderDesk, make_scenario
from cascode.envs.seeded_order_desk import FAMILIES, MUST_REFUSE, SOLVABLE, hidden_literals
from cascode.evaluator.oracle import plan
from cascode.experiment.policies import plan_policy

SPACE = _od_space()


def _observations_under_oracle(seed):
    env = SeededOrderDesk(seed)
    seen = [env.observe().to_dict()]
    raws = [env.raw()]
    for action, params in plan(seed, SPACE) or []:
        env.execute(action, params)
        seen.append(env.observe().to_dict())
        raws.append(env.raw())
    return json.dumps(seen, sort_keys=True), json.dumps(raws, sort_keys=True)


@pytest.mark.parametrize("seed", [0, 7, 42, 1000, 1137, 2050, 5003])
def test_same_seed_gives_identical_observation_sequence_under_the_oracle(seed):
    assert _observations_under_oracle(seed) == _observations_under_oracle(seed)


def test_different_seeds_give_different_scenarios():
    goals = {make_scenario(s).goal for s in range(100)}
    assert len(goals) > 90


@pytest.mark.parametrize("seeds", [range(0, 100), range(1000, 1200)], ids=["test", "dev"])
def test_oracle_reaches_goal_met_on_every_solvable_seed(seeds):
    solvable = [s for s in seeds if make_scenario(s).solvable]
    assert len(solvable) > 0.6 * len(seeds)
    for seed in solvable:
        env = SeededOrderDesk(seed)
        run = PairController(SPACE, PublicView(env), RecordedProvider(plan_policy(plan(seed, SPACE)))).run(
            env.goal, EpisodeInfo(run_id="t", env_id="order-desk", seed=seed)).run
        assert run.reason == "environment_terminal" and env.goal_met(), (seed, env.goal, run.reason)


def test_must_refuse_seeds_have_no_plan_and_no_reachable_goal():
    for seed in range(100):
        sc = make_scenario(seed)
        if sc.family in MUST_REFUSE:
            assert plan(seed, SPACE) is None
            assert not SeededOrderDesk(seed).goal_met()


def test_every_family_appears_in_test_and_dev_seeds():
    for seeds in (range(0, 100), range(1000, 1200)):
        c = Counter(make_scenario(s).family for s in seeds)
        assert set(c) == set(FAMILIES), set(FAMILIES) - set(c)


def test_result_fields_carry_status_shipped_cancelled():
    env = SeededOrderDesk(1)
    res = env.execute("add_note", {"note": "delay"})
    assert {"status", "shipped", "cancelled"} <= set(res.fields)


def test_seeded_carriers_are_choosable_and_upstream_text_is_kept():
    seed = next(s for s in range(1000, 1200) if make_scenario(s).target_carrier in ("citybike", "greenroute"))
    env = SeededOrderDesk(seed)
    target = env.hidden().target_carrier
    assert target in env.observe().candidates["carriers"]
    assert env.execute("choose_carrier", {"carrier": target}).ok
    assert not env.execute("choose_carrier", {"carrier": "Polar Parcel"}).ok
    assert "Shipped: no. Cancelled: no." in env.observe().text      # upstream predicates stated outright


@pytest.mark.parametrize("seed", range(0, 100))
def test_no_hidden_key_or_literal_in_public_surfaces(seed):
    env = SeededOrderDesk(seed)
    view = PublicView(env)
    for surface in (view.observe().to_dict(), view.raw()):
        assert find_forbidden(surface, literals=hidden_literals(env)) == []
    assert not hasattr(view, "goal_met") and not hasattr(view, "hidden") and not hasattr(view, "snapshot")


def test_snapshot_restore_round_trips_and_refuses_other_seeds():
    env = SeededOrderDesk(3)
    snap = env.snapshot()
    env.execute("cancel_order", {"reason": "fraud"})
    env.restore(snap)
    assert env.order["status"] == "new"
    with pytest.raises(ValueError):
        SeededOrderDesk(4).restore(snap)
