"""BabyAIEnv (M9): BALROG's configuration, deterministic by seed, solvable by the oracle, nothing hidden leaks."""
import json
from collections import Counter

import pytest

pytest.importorskip("minigrid")

from s1pair.core import ActionSpace, RecordedDecider as RecordedProvider  # noqa: E402
from s1pair.loop.controller import EpisodeInfo, PairController  # noqa: E402

from s1pair.contracts import find_forbidden  # noqa: E402
from s1pair.envs.babyai import ACTIONS, SPLITS, SUBTASKS, BabyAIEnv, PublicView, hidden_literals, subtask_of  # noqa: E402
from s1pair.evaluator.babyai_oracle import distance, optimal_actions, plan  # noqa: E402
from s1pair.experiment.policies import plan_policy  # noqa: E402


def _trace(seed, actions):
    env = BabyAIEnv(seed)
    out = [env.raw()]
    for a in actions:
        env.execute(a, {})
        out.append(env.raw())
    return json.dumps(out, sort_keys=True)


def test_balrog_action_names_and_indices():
    assert [name for name, _ in ACTIONS.values()] == ["turn left", "turn right", "go forward", "pick up", "drop", "toggle"]
    assert [i for _, i in ACTIONS.values()] == list(range(6))


@pytest.mark.parametrize("seed", [0, 3, 7, 1004])
def test_same_seed_gives_identical_observations(seed):
    actions = ["go_forward", "turn_left", "go_forward", "pick_up", "turn_right", "toggle", "go_forward"]
    assert _trace(seed, actions) == _trace(seed, actions)


def test_test_split_is_ten_seeds_per_subtask_like_balrog():
    assert Counter(subtask_of(s) for s in SPLITS["test"]) == {t: 10 for t in SUBTASKS}


def test_missions_match_their_subtask():
    words = {"goto": "go to", "pickup": "pick up", "open": "open", "putnext": "put", "pick_up_seq_go_to": "go to"}
    for seed in range(10):
        env = BabyAIEnv(seed)
        assert words[env.subtask] in env.goal, (seed, env.subtask, env.goal)


def test_snapshot_restore_replays_identically():
    env = BabyAIEnv(12)
    env.execute("turn_left", {})
    snap = env.snapshot()
    seq = ["go_forward", "go_forward", "turn_right", "pick_up"]
    first = [env.execute(a, {}).text for a in seq]
    env.restore(snap)
    assert [env.execute(a, {}).text for a in seq] == first


@pytest.mark.parametrize("seed", list(range(0, 10)))
def test_oracle_plan_earns_reward_through_the_controller(seed):
    env = BabyAIEnv(seed)
    p = plan(seed)
    assert p, (seed, env.goal)
    run = PairController(_space(), PublicView(env), RecordedProvider(plan_policy([(a, {}) for a in p])), max_steps=128,
                         stop_on_repeat=False).run(env.goal, EpisodeInfo(run_id="t", env_id="babyai", seed=seed)).run
    assert env.goal_met() and env.reward_total() > 0, (seed, env.goal, run.reason)


def test_wrong_step_increases_distance_and_optimal_step_decreases_it():
    env = BabyAIEnv(0)
    d = distance(env)
    good = optimal_actions(env)
    assert d and good
    snap = env.snapshot()
    for a in ACTIONS:
        env.restore(snap)
        env.execute(a, {})
        dd = 0 if env.goal_met() else distance(env)
        assert (dd == d - 1) == (a in good), (a, d, dd)


def test_raw_and_observe_carry_no_hidden_facts():
    for seed in range(5):
        env = BabyAIEnv(seed)
        view = PublicView(env)
        for a in plan(seed):
            for payload in (view.raw(), view.observe().to_dict()):
                assert not find_forbidden(payload, hidden_literals(env)), payload
                assert "reward" not in json.dumps(payload)
            view.execute(a, {})
        assert not hasattr(view, "goal_met") and not hasattr(view, "snapshot") and not hasattr(view, "grid_text")


def test_actions_after_the_end_are_refused():
    env = BabyAIEnv(2)
    for a in plan(2):
        env.execute(a, {})
    assert env.terminal and env.goal_met()
    assert not env.execute("go_forward", {}).ok


def test_grid_text_shows_agent_and_walls():
    env = BabyAIEnv(0)
    g = env.grid_text()
    assert g.splitlines()[0] == "##" * env._u.grid.width
    assert sum(g.count(c) for c in ">v<^") >= 1


def _space():
    return ActionSpace.from_dict({"instructions": "play", "actions": {
        name: {"description": balrog, "risk": "read"} for name, (balrog, _) in ACTIONS.items()}})
