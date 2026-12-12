"""Cascade (plan §2c, the boundary doc's "configured, not coded"): an ordered list of tiers, each one a `Decider`.

A tier either answers (it returns a `Decision`) or raises `Pass`, and the next tier is asked. The cascade is itself a
`Decider`, so the controller needs no change: `PairController(space, env, cascade, ...)`. A cascade of one decision model is
today's `s1_only`; a cache or a kNN ahead of it is a longer list. No tier assumes another is present. System 2 is not in
the list: it is what the controller hands over to when the gate refuses what the cascade answered.

    cascade = Cascade([("cache", ExactCache(...)), ("decider", WireDecider(...))])
    cascade = build(["cache", "decider"], {"cache": lambda: ExactCache(...), "decider": lambda: WireDecider(...)})

`learn(state, questions, answers, source)` is passed on to every tier that has one, so that a tier can be fed from
System 2's answers and a person's. It is never called with a label or a reward (modules.md §7 hidden keys).
"""
from __future__ import annotations

from typing import Callable

from .decider import Decision, DeciderError


class Pass(Exception):
    """This tier does not answer this step."""


class NoTierAnswered(Pass, DeciderError):
    """Every tier passed. To an enclosing cascade this is one more pass; with nothing enclosing it, it is the decider error
    the controller already handles."""

    def __init__(self, message: str = "no tier of the cascade answered"):
        DeciderError.__init__(self, message)


class Cascade:
    def __init__(self, tiers: list[tuple[str, object]], router: Callable | None = None):
        if not tiers:
            raise ValueError("a cascade needs at least one tier")
        names = [n for n, _ in tiers]
        if len(set(names)) != len(names):
            raise ValueError(f"tier names must be unique: {names}")
        self.tiers = list(tiers)
        self.router = router      # (state, questions) -> the tier names to ask, in order (core/situation.py); None: all
        if router is not None:
            check_router(router, names)
        self.model = tiers[-1][1].model if hasattr(tiers[-1][1], "model") else "cascade"

    def decide(self, state, questions: dict) -> Decision:
        order = self.tiers
        if self.router is not None:
            by_name = dict(self.tiers)
            names = list(self.router(state, questions))
            unknown = [n for n in names if n not in by_name]
            if unknown:             # a router's typo is an error, not a tier skipped without a word
                raise DeciderError(f"the router named tiers this cascade does not have: {unknown}; "
                                   f"it has {list(by_name)}")
            order = [(n, by_name[n]) for n in names]
        for name, tier in order:
            try:
                dec = tier.decide(state, questions)
            except Pass:
                continue
            dec.tier = f"{name}/{dec.tier}" if dec.tier else name      # a nested cascade's tier is a path
            if self.router is not None:
                dec.situation = getattr(self.router, "last", "")
            return dec
        raise NoTierAnswered()

    def learn(self, state, questions: dict, answers: dict, source: str) -> None:
        for _, tier in self.tiers:
            fn = getattr(tier, "learn", None)
            if callable(fn):
                fn(state, questions, answers, source)

    @property
    def customer_yes(self) -> bool:
        return any(getattr(t, "customer_yes", False) for _, t in self.tiers)

    @customer_yes.setter
    def customer_yes(self, value: bool) -> None:          # the controller sets it on its decider (the explicit-yes rule)
        for _, tier in self.tiers:
            if hasattr(tier, "customer_yes"):
                tier.customer_yes = value

    def close(self) -> None:
        for _, tier in self.tiers:
            fn = getattr(tier, "close", None)
            if callable(fn):
                fn()


def check_router(router, names: list[str]) -> None:
    """A router that shows its rules (core/situation.py `SituationRouter`: `rules` and `default`) is checked when the cascade
    is built: every tier it names must be one of the cascade's, and it needs a default with at least one tier, or every
    state no situation matches would raise `NoTierAnswered` (2026-12-12: a misspelled name was skipped silently). A plain
    callable router is checked on each call instead (`Cascade.decide`)."""
    rules, default = getattr(router, "rules", None), getattr(router, "default", None)
    if rules is None or default is None:
        return
    for r in [*rules, default]:
        unknown = [t for t, _ in r["tiers"] if t not in names]
        if unknown:
            raise ValueError(f"situation {r['name']!r} names tiers this cascade does not have: {unknown}; it has {names}")
    if not default["tiers"]:
        raise ValueError("the router has no default tiers: a state no situation matches would have no tier to ask. "
                         "Give it `default: {tiers: [...]}`")


def build(spec: list, registry: dict[str, Callable[..., object]], router: Callable | None = None) -> Cascade:
    """A cascade from configuration: `spec` is a list of tier names, or of `{tier: name, **options}`; `registry` maps a
    name to a factory that takes the options and returns the tier. An unknown name is an error, not a skipped tier."""
    tiers = []
    for item in spec:
        name, opts = (item, {}) if isinstance(item, str) else ({**item}.pop("tier"), {k: v for k, v in item.items() if k != "tier"})
        if name not in registry:
            raise ValueError(f"no tier called {name!r}; known: {', '.join(sorted(registry))}")
        tiers.append((name, registry[name](**opts)))
    return Cascade(tiers, router)
