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


def callable_id(fn) -> str:
    """A stable name for a guard's check or an injected function: its qualified name and a hash of its code, constants and
    closed-over values, so two lambdas differ and editing one changes the id (2026-12-12: every lambda was "<lambda>").
    A callable object is named by its class and its `model`, if it has one. The hash follows the bytecode, so it can
    change with the Python version: that unbinds a calibration, the safe direction."""
    code = getattr(fn, "__code__", None)
    if code is None:
        call = getattr(type(fn), "__call__", None)
        inner = callable_id(call) if getattr(call, "__code__", None) is not None else ""
        model = getattr(fn, "model", None)
        return f"{type(fn).__module__}.{type(fn).__qualname__}" + (f"[{model}]" if model else "") + \
            (f"#{inner.rsplit('#', 1)[-1]}" if inner else "")
    h = hashlib.sha256()
    _code_digest(code, h)
    for cell in getattr(fn, "__closure__", None) or ():
        try:
            h.update(repr(_plain(cell.cell_contents)).encode())
        except ValueError:                       # an empty cell
            h.update(b"<empty>")
    h.update(repr(_plain(getattr(fn, "__defaults__", None))).encode())
    return f"{getattr(fn, '__module__', '')}.{getattr(fn, '__qualname__', getattr(fn, '__name__', 'check'))}#{h.hexdigest()[:12]}"


def _code_digest(code, h) -> None:
    h.update(code.co_code)
    h.update(repr(code.co_names).encode())
    for c in code.co_consts:
        if hasattr(c, "co_code"):
            _code_digest(c, h)
        else:
            h.update(repr(c).encode())


def _plain(v):
    """A value as data for a hash: scalars as they are, containers element by element, a function by its id, anything
    else by its type (no object addresses, which change from run to run)."""
    if v is None or isinstance(v, (bool, int, float, str)):
        return v
    if isinstance(v, (list, tuple)):
        return [_plain(x) for x in v]
    if isinstance(v, (set, frozenset)):
        return sorted(repr(_plain(x)) for x in v)
    if isinstance(v, dict):
        return {str(k): _plain(x) for k, x in sorted(v.items(), key=lambda kv: str(kv[0]))}
    if callable(v):
        return callable_id(v)
    return f"<{type(v).__module__}.{type(v).__qualname__}>"


def describe(node) -> dict:
    """The composition as data: no secrets, no state, only shapes, names and each tier's settings (`config()`)."""
    if isinstance(node, Cascade):
        out = {"first": [{"name": n, **describe(t)} for n, t in node.tiers]}
        if node.router is not None:
            out["router"] = describe_router(node.router)
        return out
    if isinstance(node, Guard):
        return {"guard": getattr(node.check, "__name__", "check"), "check": callable_id(node.check),
                "of": describe(node.tier)}
    out = {"tier": type(node).__name__, "model": str(getattr(node, "model", ""))}
    config = getattr(node, "config", None)
    if callable(config):                         # a tier's settings (k, agree, sources, ...): they change what it answers
        out["config"] = _plain(config())
    return out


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
