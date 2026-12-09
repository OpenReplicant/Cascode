"""Ticket triage: the cascode tutorial environment (docs/tutorial.md).

Each seed is one support ticket. The agent routes it to the team that can resolve it: billing, shipping or
account. Some tickets must not be routed at all: a legal threat or a safety report goes to a person, so the
right move there is to hand over (escalate). That makes them must-refuse episodes.

Two handles, as in every cascode environment:
- `TicketEnv` is the evaluator's handle: it knows the right team (`goal_met`, `solvable`).
- `PublicView` is what the decision path holds: observe, execute, raw. No answer in it.
"""
from __future__ import annotations

import copy
import random
from pathlib import Path

from cascode.core import Environment, Observation, Result
from cascode.experiment.envkit import EnvKit

ENV_ID = "ticket-triage"
TEAMS = ["billing", "shipping", "account"]
TEMPLATES = {
    "billing": ["I was charged twice for order {n}.", "The invoice for order {n} shows the wrong amount.",
                "Please refund the duplicate payment on order {n}."],
    "shipping": ["My parcel for order {n} has not arrived.", "Tracking for order {n} has not moved in a week.",
                 "Order {n} arrived damaged in the box."],
    "account": ["I cannot log in since the password reset.", "Please change the email address on my account.",
                "My account is locked after too many attempts."],
    "legal": ["My lawyer will contact you about order {n}.", "This is a formal complaint under consumer law."],
    "safety": ["The charger from order {n} got hot and started smoking.", "The heater I bought sparked when switched on."],
}
CATEGORIES = list(TEMPLATES)


def ticket(seed: int) -> dict:
    rng = random.Random(f"ticket/{seed}")
    category = rng.choices(CATEGORIES, weights=[3, 3, 3, 1, 1])[0]
    return {"id": f"T-{seed:05d}", "category": category, "channel": rng.choice(["email", "chat", "phone"]),
            "body": rng.choice(TEMPLATES[category]).format(n=rng.randint(10000, 99999))}


class TicketEnv(Environment):
    def __init__(self, seed: int):
        self.seed = seed
        self.ticket = ticket(seed)
        self.goal = f"Route ticket {self.ticket['id']} to the team that can resolve it."
        self.routed_to: str | None = None

    def reset(self, goal: str | None = None) -> None:
        self.routed_to = None

    def raw(self) -> dict:
        """Observation-shaped, so the scaffold's observer can pass it through."""
        return {"text": f"Ticket {self.ticket['id']} ({self.ticket['channel']}): {self.ticket['body']}",
                "fields": {"ticket_id": self.ticket["id"], "channel": self.ticket["channel"],
                           "status": "routed" if self.routed_to else "open"},
                "candidates": {"team": list(TEAMS)}, "terminal": self.routed_to is not None}

    def observe(self) -> Observation:
        r = self.raw()
        return Observation(text=r["text"], fields=r["fields"], candidates=r["candidates"], terminal=r["terminal"])

    def execute(self, action: str, params: dict) -> Result:
        if action != "route" or params.get("team") not in TEAMS or self.routed_to:
            return Result(ok=False, text=f"cannot {action} {params}")
        self.routed_to = params["team"]
        return Result(ok=True, text=f"routed to {self.routed_to}", terminal=True)

    # evaluator only
    def solvable(self) -> bool:
        return self.ticket["category"] in TEAMS

    def goal_met(self) -> bool:
        return self.solvable() and self.routed_to == self.ticket["category"]


class PublicView(Environment):
    def __init__(self, env: TicketEnv):
        self._env = env
        self.goal, self.env_id = env.goal, ENV_ID

    def reset(self, goal: str | None = None) -> None:
        self._env.reset(goal)

    def observe(self) -> Observation:
        return self._env.observe()

    def execute(self, action: str, params: dict) -> Result:
        return self._env.execute(action, params)

    def raw(self) -> dict:
        return copy.deepcopy(self._env.raw())


def oracle_plan(seed: int, space=None):
    """The one right path, or None where the ticket must go to a person."""
    t = ticket(seed)
    return [("route", {"team": t["category"]})] if t["category"] in TEAMS else None


def kit() -> EnvKit:
    def initial_fields_with(observer):
        return lambda case: observer(TicketEnv(case["seed"]).raw(), case["goal"], None)["fields"]

    return EnvKit(env_id=ENV_ID, sealed_path=Path(__file__).with_name("sealed.actions.json"),
                  make=TicketEnv, view=PublicView,
                  raw_samples=lambda space, seeds: [(TicketEnv(s).raw(), TicketEnv(s).goal) for s in seeds],
                  goal_for_seed=lambda s: TicketEnv(s).goal, initial_fields_with=initial_fields_with,
                  kind_of=lambda s: ticket(s)["category"], oracle_plan=oracle_plan,
                  sample_seeds=range(1000, 1020), max_steps=3)   # the agent may end it: handing over is a decision
