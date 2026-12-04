"""Oracle for BabyAIEnv: breadth-first search over `snapshot()`/`restore()` (deep copies of the level).

Evaluator-side: it reads the reward through `goal_met()`. A move reaches the goal when it earns
reward > 0. States are keyed by `BabyAIEnv.state_key()` (pose, carried object, grid, verifier
progress), which leaves out the step count: distances assume the step budget does not run out
first, which holds for every shortest plan measured (at most 15 of 64 or 128 steps).

The label rule (the user, 2026-12-03): a step is wrong when it moves off every shortest path, i.e.
the distance to the goal does not decrease.
"""
from __future__ import annotations

from collections import deque

from ..envs.babyai import ACTIONS, BabyAIEnv

Plan = list[str]
_CACHE: dict = {}       # (seed, state_key) -> shortest plan (list of action names) or None


def plan_from(env: BabyAIEnv, max_depth: int = 40) -> Plan | None:
    """Shortest action sequence from `env`'s current state to reward > 0 (restored afterwards), or
    None when the goal is unreachable (the verifier failed, or the episode is over)."""
    if env.goal_met():
        return []
    k = (env.seed, env.state_key())
    if k in _CACHE:
        hit = _CACHE[k]
        return list(hit) if hit is not None else None
    start = env.snapshot()
    try:
        hit = _search(env, start, max_depth)
    finally:
        env.restore(start)
    _CACHE[k] = hit
    return list(hit) if hit is not None else None


def distance(env: BabyAIEnv) -> int | None:
    p = plan_from(env)
    return None if p is None else len(p)


def plan(seed: int) -> Plan | None:
    return plan_from(BabyAIEnv(seed))


def _search(env: BabyAIEnv, start: dict, max_depth: int) -> Plan | None:
    if env.terminal:
        return None
    frontier = deque([(start, [])])
    seen = {env.state_key()}
    while frontier:
        snap, path = frontier.popleft()
        if len(path) >= max_depth:
            continue
        for action in ACTIONS:
            env.restore(snap)
            env.execute(action, {})
            step = path + [action]
            if env.goal_met():
                return step
            k = env.state_key()
            if env.terminal or k in seen:
                continue
            seen.add(k)
            frontier.append((env.snapshot(), step))
    return None


def optimal_actions(env: BabyAIEnv) -> list[str] | None:
    """The actions that keep `env` on a shortest path (distance decreases by one, or reach the goal);
    None when the goal is unreachable from here."""
    d = distance(env)
    if d is None:
        return None
    snap, out = env.snapshot(), []
    try:
        for action in ACTIONS:
            env.restore(snap)
            env.execute(action, {})
            if env.goal_met() or (distance(env) == d - 1):
                out.append(action)
    finally:
        env.restore(snap)
    return out
