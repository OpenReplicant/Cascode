"""Oracle for SeededOrderDesk: breadth-first search over snapshot()/restore() (harness-spec §4).

Evaluator-side: it calls `goal_met()`. Actions and parameter values are enumerated through the
upstream compiler (`ActionSpace.compile` on the environment's own candidates), so the oracle can only
do what the reflex could be offered.
"""
from __future__ import annotations

import itertools
import json
from collections import deque

from systemone_harness import ActionSpace

from ..envs.seeded_order_desk import SeededOrderDesk

Plan = list[tuple[str, dict]]


def _moves(env: SeededOrderDesk, space: ActionSpace, canonical_picks: bool):
    obs = env.observe()
    compiled = space.compile(obs.candidates)
    notes = set(env.order["notes"])
    for name in compiled.feasible:
        if canonical_picks and name == "pick_item":
            # pick order never changes what is reachable; offering only the first unpicked item keeps
            # the search small without changing the length of the shortest plan
            yield name, {"item": next(iter(compiled.questions[compiled.param_keys[name]["item"]]["criteria"]))}
            continue
        keys = compiled.param_keys[name]
        options = []
        for pname, key in keys.items():
            q = compiled.questions[key]
            options.append([(pname, v) for v in q["criteria"]] if q["type"] == "choice" else [(pname, True)])
        for combo in itertools.product(*options):
            params = dict(combo)
            if name == "add_note" and params.get("note") in notes:
                continue        # a repeated note never shortens a plan; keeps the search finite
            yield name, params


def _key(env: SeededOrderDesk) -> str:
    o = dict(env.order)
    o["notes"] = sorted(set(o["notes"]))
    return json.dumps(o, sort_keys=True)


def plan(seed: int, space: ActionSpace, max_depth: int = 12, canonical_picks: bool = True) -> Plan | None:
    """Shortest action sequence reaching `goal_met()` from reset, or None (must-refuse, or unreachable)."""
    sig = json.dumps(space.to_dict(), sort_keys=True)
    hit = _CACHE.get((seed, sig, max_depth, canonical_picks), _MISS)
    if hit is _MISS:
        hit = _CACHE[(seed, sig, max_depth, canonical_picks)] = _plan(seed, space, max_depth, canonical_picks)
    return [(a, dict(p)) for a, p in hit] if hit is not None else None


_CACHE: dict = {}
_MISS = object()


def _plan(seed: int, space: ActionSpace, max_depth: int, canonical_picks: bool) -> Plan | None:
    return plan_from(SeededOrderDesk(seed), space, max_depth, canonical_picks)


def plan_from(env: SeededOrderDesk, space: ActionSpace, max_depth: int = 12,
              canonical_picks: bool = True) -> Plan | None:
    """Shortest plan from `env`'s current state (restored afterwards), or None. Cached by (seed, state,
    action space, depth): the order desk is deterministic, and labels, offline policies and the
    offline System 2 ask the same states again and again."""
    if not env.hidden().solvable:
        return None     # goal_met() is False in every state of a must-refuse scenario; a search only confirms it
    k = (env.seed, _key(env), _sig(space), max_depth, canonical_picks)
    hit = _FROM_CACHE.get(k, _MISS)
    if hit is _MISS:
        start = env.snapshot()
        try:
            hit = _FROM_CACHE[k] = _search(env, start, space, max_depth, canonical_picks)
        finally:
            env.restore(start)
    return [(a, dict(p)) for a, p in hit] if hit is not None else None


_FROM_CACHE: dict = {}
_SIGS: dict[int, tuple[object, str]] = {}


def _sig(space: ActionSpace) -> str:
    held = _SIGS.get(id(space))
    sig = json.dumps(space.to_dict(), sort_keys=True) if held is None or held[0] is not space else held[1]
    _SIGS[id(space)] = (space, sig)
    return sig


def _search(env: SeededOrderDesk, start: dict, space: ActionSpace, max_depth: int, canonical_picks: bool) -> Plan | None:
    if env.goal_met():
        return []
    frontier = deque([(start, [])])
    seen = {_key(env)}
    while frontier:
        snap, path = frontier.popleft()
        if len(path) >= max_depth:
            continue
        env.restore(snap)
        for action, params in list(_moves(env, space, canonical_picks)):
            env.restore(snap)
            res = env.execute(action, params)
            if not res.ok:
                continue
            step = path + [(action, params)]
            if env.goal_met():
                return step
            k = _key(env)
            if k in seen or res.terminal:
                continue
            seen.add(k)
            frontier.append((env.snapshot(), step))
    return None


# ---------------------------------------------------------------- distances for labels

_GRAPHS: dict = {}


def distances(seed: int, space: ActionSpace) -> dict[str, int]:
    """Shortest number of actions to `goal_met()` from every state reachable from reset (key -> d),
    computed once per (seed, space): a forward exploration over every move, then a reverse
    breadth-first search from the goal states. Unreachable-goal states are absent."""
    k = (seed, _sig(space))
    if k in _GRAPHS:
        return _GRAPHS[k]
    env = SeededOrderDesk(seed)
    parents: dict[str, set[str]] = {}
    goals: set[str] = set()
    if env.hidden().solvable:
        start = env.snapshot()
        frontier = deque([start])
        seen = {_key(env)}
        while frontier:
            snap = frontier.popleft()
            env.restore(snap)
            here = _key(env)
            for action, params in list(_moves(env, space, canonical_picks=False)):
                env.restore(snap)
                res = env.execute(action, params)
                if not res.ok:
                    continue
                child = _key(env)
                parents.setdefault(child, set()).add(here)
                if env.goal_met():
                    goals.add(child)
                if child in seen or res.terminal:
                    continue
                seen.add(child)
                frontier.append(env.snapshot())
    dist = {g: 0 for g in goals}
    queue = deque(goals)
    while queue:
        node = queue.popleft()
        for p in parents.get(node, ()):
            if p not in dist:
                dist[p] = dist[node] + 1
                queue.append(p)
    _GRAPHS[k] = dist
    return dist
