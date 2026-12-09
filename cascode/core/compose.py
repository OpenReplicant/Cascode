"""Composing a cascade in plain Python (2026-12-09): the workflow is a small Python file, run in process.

    # profile.py: trusted host code (an operator's or an environment's), never a skill's
    from cascode.core.compose import first, guard

    def cascade(env):
        return first(                                   # keyword names are the tiers' names, in order
            cache=ExactCache(store=env.store),
            lookups=guard(lambda s: s["observation"].get("authenticated"), nearest_case(env.store)),
            model=env.decider,
            router=env.router,                          # optional: the situations that gate tiers (core/situation.py)
        )

A tier is anything with `decide(state, questions) -> Decision` that may raise `Pass`; a cascade is a tier, so groups nest.
Composition costs about a microsecond per decision (three tiers, two passing); what a step costs is inside its tier.
`describe` turns a composition into plain data (for the trace, a config hash, the catalog and graphboard), and
`config_hash` pins a calibration to it: change the composition and the hash changes. `load_profile` imports a profile file
by path. A profile is code that runs with the host's rights, so it comes from the operator, not from System 2 or a skill;
what System 2 writes stays data (situations, observers in the sandbox) that a profile loads.
"""
from __future__ import annotations

import hashlib
import importlib.util
import json
from pathlib import Path
from typing import Callable

from .cascade import Cascade, Pass


def first(router=None, **tiers) -> Cascade:
    """The first tier that answers wins. Keyword order is the order of asking."""
    return Cascade(list(tiers.items()), router)


class Guard:
    """A tier that is asked only when `check(state)` is true; otherwise it passes."""

    def __init__(self, check: Callable[[dict], bool], tier):
        self.check, self.tier = check, tier
        self.model = getattr(tier, "model", "guard")

    def decide(self, state, questions):
        if not self.check(state):
            raise Pass()
        return self.tier.decide(state, questions)

    def learn(self, state, questions, answers, source):
        fn = getattr(self.tier, "learn", None)
        if callable(fn):
            fn(state, questions, answers, source)

    def close(self):
        fn = getattr(self.tier, "close", None)
        if callable(fn):
            fn()


def guard(check: Callable[[dict], bool], tier) -> Guard:
    return Guard(check, tier)


def describe(node) -> dict:
    """The composition as data: no secrets, no state, only shapes and names."""
    if isinstance(node, Cascade):
        out = {"first": [{"name": n, **describe(t)} for n, t in node.tiers]}
        if node.router is not None:
            out["router"] = describe_router(node.router)
        return out
    if isinstance(node, Guard):
        return {"guard": getattr(node.check, "__name__", "check"), "of": describe(node.tier)}
    return {"tier": type(node).__name__, "model": str(getattr(node, "model", ""))}


def describe_router(router) -> dict:
    rules = getattr(router, "rules", [])
    return {"situations": [{"name": r["name"], "tiers": [[t, g] for t, g in r["tiers"]],
                            "target_error": r["target_error"], "min_n": r["min_n"]} for r in rules],
            "default": [[t, g] for t, g in getattr(router, "default", {}).get("tiers", [])]}


def config_hash(node) -> str:
    return hashlib.sha256(json.dumps(describe(node), sort_keys=True).encode()).hexdigest()[:16]


def load_profile(path: str | Path, env=None):
    """Import a profile file and return what its `cascade(env)` builds. The file is trusted host code."""
    path = Path(path)
    spec = importlib.util.spec_from_file_location(f"cascode_profile_{path.stem}", path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    if not callable(getattr(module, "cascade", None)):
        raise ValueError(f"{path} must define cascade(env)")
    return module.cascade(env)
