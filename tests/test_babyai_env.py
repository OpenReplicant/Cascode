"""BabyAIEnv (M9): BALROG's configuration, deterministic by seed, solvable by the oracle, nothing hidden leaks."""
import json
from collections import Counter

import pytest

pytest.importorskip("minigrid")

from cascode.core import ActionSpace, RecordedDecider as RecordedProvider  # noqa: E402
from cascode.loop.controller import EpisodeInfo, PairController  # noqa: E402

from cascode.contracts import find_forbidden  # noqa: E402
from cascode.envs.babyai import ACTIONS, SPLITS, SUBTASKS, BabyAIEnv, PublicView, hidden_literals, subtask_of  # noqa: E402
from cascode.evaluator.babyai_oracle import distance, optimal_actions, plan  # noqa: E402
from cascode.experiment.policies import plan_policy  # noqa: E402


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


def _trace(seed, actions, verdicts=None):
    env, steps = BabyAIEnv(seed), []
    for i, a in enumerate(actions):
        v = (verdicts or {}).get(i, "run")
        res = env.execute(a, {}) if v == "run" else None
        steps.append({"action": a, "verdict": v, "result": None if res is None else {"ok": res.ok}})
    return {"run_id": f"t-{seed}", "episode": {"env_id": "babyai", "seed": seed}, "steps": steps}


def test_labeler_marks_the_oracle_plan_optimal_and_detours_wrong():
    from cascode.evaluator.labeler import BabyAILabeler
    seed = 1000
    p = plan(seed)
    labs = BabyAILabeler().label_trace(_trace(seed, p))
    assert [x.label for x in labs] == ["optimal"] * len(p)
    # Turning away first moves off every shortest path (game label rule), unless it is itself optimal
    first = "turn_left" if "turn_left" not in optimal_actions(BabyAIEnv(seed)) else "turn_right"
    if first not in optimal_actions(BabyAIEnv(seed)):
        lab = BabyAILabeler().label_trace(_trace(seed, [first]))[0]
        assert lab.label == "wrong" and lab.alternatives == optimal_actions(BabyAIEnv(seed))


def test_labeler_skips_refused_steps_in_the_replay():
    from cascode.evaluator.labeler import BabyAILabeler
    seed = 1001
    p = plan(seed)
    t = _trace(seed, [p[0]] + p, verdicts={0: "refused"})
    labs = BabyAILabeler().label_trace(t)
    assert labs[0].label == "optimal" and all(x.label == "optimal" for x in labs[1:])


def test_games_offer_no_finish_to_either_system():
    """BALROG's agent cannot end an episode; the profile's agent_stops=False removes finish for System 1
    (no choice, no goal_reached question) and stop replies for System 2."""
    import copy
    from cascode.core import FINISH, GOAL_REACHED, NEXT_ACTION
    from cascode.experiment.envkit import babyai, order_desk
    from cascode.s2.client import SYSTEM, SYSTEM_NO_STOP, system_prompt
    from cascode.skill.loader import load
    assert babyai().agent_stops is False and order_desk().agent_stops is True
    space = copy.deepcopy(load("skills/babyai").space)
    space.finish = False
    c = space.compile(PublicView(BabyAIEnv(0)).observe().candidates)
    assert FINISH not in c.questions[NEXT_ACTION]["criteria"] and GOAL_REACHED not in c.questions
    assert "finish" not in c.questions[NEXT_ACTION]["instructions"]
    assert system_prompt(False) == SYSTEM_NO_STOP and '"mode": "stop"' not in SYSTEM_NO_STOP
    assert system_prompt(True) == SYSTEM


def test_controller_rejects_a_stop_reply_when_the_environment_ends_episodes():
    class StopS2:
        model = "fake"
        def respond(self, packet, skill_md):
            return {"mode": "stop", "outcome": "finish", "why": "adjacent", "usage": {}, "model": "fake",
                    "handoff_id": packet["handoff_id"], "latency_ms": 1, "contract": "c0"}
    from cascode.skill.loader import load
    import copy
    skill = load("skills/babyai")
    space = copy.deepcopy(skill.space)
    space.finish = False
    ctl = PairController(space, PublicView(BabyAIEnv(0)), None, arm="s2_only", system2=StopS2(),
                         skill_md="", max_steps=5, max_handoffs=5, stop_on_repeat=False, agent_stops=False)
    t = ctl.run(BabyAIEnv(0).goal, EpisodeInfo(run_id="t", env_id="babyai", seed=0)).trace
    assert t["reason"] == "s2_invalid" and "environment ends the episode" in (t["error"] or "")
