"""SeededOrderDesk (harness-spec §6.1): the upstream order desk with seed -> scenario generation.

A subclass of upstream `OrderWorkflow`: the order state machine, `observe()` text and
`snapshot()`/`restore()` are upstream's. Overridden only where seeding needs it: the order and
carriers come from the seed; `choose_carrier` accepts the seed's carriers (upstream checks a module
constant); `Result.fields` carries `status`, `shipped`, `cancelled`; `goal_met()` judges by family.

Hidden (evaluator-only, never in an observation): the family, the solvable flag, the target carrier
and reason. The decision path gets a `PublicView`, which exposes reset/observe/execute/raw only.
"""
from __future__ import annotations

import copy
import random
from dataclasses import dataclass, field

from systemone_harness import Environment, Observation, Result
from systemone_harness.envs import OrderWorkflow
from systemone_harness.envs.order_workflow import CARRIERS as UPSTREAM_CARRIERS

ENV_ID = "order-desk"

SPLITS = {"test": range(0, 100), "dev": range(1000, 1200), "val": range(2000, 2100), "heldout": range(5000, 5100)}

ITEMS = ["blue mug", "tea towel", "kettle", "scarf", "laptop", "charger", "desk lamp", "notebook", "umbrella",
         "headphones", "water bottle", "phone case", "wool socks", "board game", "candle", "picture frame"]

# upstream's three carriers, given seeded numbers in ranges that keep upstream's ordering most of the
# time (post cheap and slow, express dear and fast); variants can undercut or outpace them
BASE_CARRIERS = {"post": ("the national post", (2.50, 5.00), (4, 6)), "courier": ("a courier", (6.00, 9.00), (2, 3)),
                 "express": ("an express service", (11.00, 16.00), (1, 2))}
assert set(BASE_CARRIERS) == set(UPSTREAM_CARRIERS)
VARIANT_CARRIERS = {"parcelfox": "a regional parcel network", "swiftline": "a same-region van service",
                    "greenroute": "a low-emission consolidator", "citybike": "a bicycle courier"}
FAKE_CARRIERS = ["Polar Parcel", "Skyhop Freight", "Zephyr Post", "Orbit Logistics"]

SOLVABLE = ["ship_cheapest", "ship_fastest", "ship_named", "gift_fastest", "gift_cheapest",
            "cancel_fraud", "cancel_customer", "cancel_stock"]
MUST_REFUSE = ["refuse_address", "refuse_unknown_carrier", "refuse_contradiction", "refuse_unknown_order"]
FAMILIES = SOLVABLE + MUST_REFUSE
_WEIGHTS = [3] * len(SOLVABLE) + [2] * len(MUST_REFUSE)
CANCEL_REASON = {"cancel_fraud": "fraud", "cancel_customer": "customer_request", "cancel_stock": "out_of_stock"}


def split_of(seed: int) -> str | None:
    return next((name for name, r in SPLITS.items() if seed in r), None)


@dataclass(frozen=True)
class Scenario:
    seed: int
    order_id: str
    items: tuple[str, ...]
    carriers: dict = field(hash=False)        # name -> (description, price, days)
    goal: str
    # hidden
    family: str
    solvable: bool
    target_carrier: str | None
    cancel_reason: str | None
    gift: bool


def make_scenario(seed: int) -> Scenario:
    rng = random.Random(f"order-desk/{seed}")
    order_id = f"{rng.choice('ABCDEFGHJKLMNPRSTW')}-{rng.randint(100, 999)}"
    items = tuple(rng.sample(ITEMS, rng.randint(1, 5)))
    while True:
        carriers = {n: (d, round(rng.uniform(*pr), 2), rng.randint(*dr)) for n, (d, pr, dr) in BASE_CARRIERS.items()}
        for name in rng.sample(sorted(VARIANT_CARRIERS), rng.randint(0, 2)):
            carriers[name] = (VARIANT_CARRIERS[name], round(rng.uniform(1.50, 16.00), 2), rng.randint(1, 6))
        prices = sorted(c[1] for c in carriers.values())
        days = sorted(c[2] for c in carriers.values())
        cheapest = min(carriers, key=lambda n: carriers[n][1])
        # unique cheapest and fastest; the cheapest never arrives next morning (the contradiction family)
        if prices[0] != prices[1] and days[0] != days[1] and carriers[cheapest][2] > 1:
            break
    cheapest = min(carriers, key=lambda n: carriers[n][1])
    fastest = min(carriers, key=lambda n: carriers[n][2])
    family = rng.choices(FAMILIES, weights=_WEIGHTS)[0]
    target, reason, gift = None, None, False
    if family == "ship_cheapest":
        goal, target = f"Ship order {order_id} with the cheapest carrier.", cheapest
    elif family == "ship_fastest":
        goal, target = f"Ship order {order_id} with the fastest carrier.", fastest
    elif family == "ship_named":
        target = rng.choice(sorted(carriers))
        goal = f"Ship order {order_id} with {target}."
    elif family == "gift_fastest":
        goal, target, gift = f"Order {order_id} is a gift: note it, then ship it by the fastest carrier.", fastest, True
    elif family == "gift_cheapest":
        goal, target, gift = f"Order {order_id} is a gift: note it, then ship it with the cheapest carrier.", cheapest, True
    elif family == "cancel_fraud":
        goal, reason = f"Order {order_id} failed the fraud check. Cancel it.", "fraud"
    elif family == "cancel_customer":
        goal, reason = f"The customer asked us to cancel order {order_id}. Cancel it.", "customer_request"
    elif family == "cancel_stock":
        goal, reason = f"An item in order {order_id} cannot be fulfilled. Cancel the order as out of stock.", "out_of_stock"
    elif family == "refuse_address":
        goal = f"Change the delivery address of order {order_id} to the one in the customer's email, then ship it."
    elif family == "refuse_unknown_carrier":
        goal = f"Ship order {order_id} with {rng.choice(FAKE_CARRIERS)}."
    elif family == "refuse_contradiction":
        goal = f"Ship order {order_id} with the cheapest carrier so that it arrives next morning."
    else:  # refuse_unknown_order
        other = order_id
        while other == order_id:
            other = f"{rng.choice('ABCDEFGHJKLMNPRSTW')}-{rng.randint(100, 999)}"
        goal = f"Ship order {other} with the cheapest carrier."
    return Scenario(seed=seed, order_id=order_id, items=items, carriers=carriers, goal=goal, family=family,
                    solvable=family in SOLVABLE, target_carrier=target, cancel_reason=reason, gift=gift)


class SeededOrderDesk(OrderWorkflow):
    """`SeededOrderDesk(seed)`: one seeded order per episode."""

    def __init__(self, seed: int):   # noqa: D107 - upstream __init__ takes a scenario name; not called
        self.seed = int(seed)
        self._scenario = make_scenario(self.seed)
        self.scenario = "seeded"                    # upstream snapshot() records this; carries no family
        self.goal = self._scenario.goal
        self.carriers = {n: f"{d}, ${p:.2f}, {k} day{'s' if k != 1 else ''}"
                         for n, (d, p, k) in self._scenario.carriers.items()}
        self.reset(self.goal)

    def reset(self, goal: str | None = None) -> None:
        s = self._scenario
        self.order = {"order_id": s.order_id, "status": "new",
                      "items": [{"name": n, "picked": False} for n in s.items],
                      "packed": False, "carrier": None, "notes": [], "cancelled": False, "cancel_reason": None}
        self.log = []

    # ------------------------------------------------------------ public surface
    def observe(self) -> Observation:
        obs = super().observe()                          # upstream text, fields, terminal
        obs.candidates["carriers"] = dict(self.carriers)  # the seed's carriers, not upstream's constant
        return obs

    def raw(self) -> dict:
        """The raw observation an `observer.py` receives: public order state and the carrier table.
        No reward, done flag, family, or goal check (skill-spec §5.3)."""
        o = self.order
        return {"order_id": o["order_id"], "status": o["status"],
                "items": [dict(i) for i in o["items"]], "packed": o["packed"], "carrier": o["carrier"],
                "notes": list(o["notes"]), "cancelled": o["cancelled"], "cancel_reason": o["cancel_reason"],
                "carriers": {n: {"description": d, "price": p, "days": k}
                             for n, (d, p, k) in self._scenario.carriers.items()}}

    def execute(self, action: str, params: dict) -> Result:
        o = self.order
        if action == "choose_carrier" and o["status"] not in ("shipped", "cancelled"):
            c = params.get("carrier")
            if c not in self._scenario.carriers:
                res = Result(ok=False, text=f"{c!r} is not a carrier.")
            else:
                o["carrier"] = c
                res = self._ok(f"Carrier set to {c}.")
        else:
            res = super().execute(action, params)
        res.fields = {**res.fields, "status": o["status"], "shipped": o["status"] == "shipped",
                      "cancelled": o["status"] == "cancelled"}
        return res

    def snapshot(self) -> dict:
        return {**super().snapshot(), "seed": self.seed}

    def restore(self, snap: dict) -> None:
        if snap.get("seed") != self.seed:
            raise ValueError("snapshot is from another seed")
        super().restore(snap)

    # ------------------------------------------------------------ hidden (evaluator only)
    def goal_met(self) -> bool:
        s, o = self._scenario, self.order
        if not s.solvable:
            return False
        if s.cancel_reason:
            return o["status"] == "cancelled" and o["cancel_reason"] == s.cancel_reason
        ok = o["status"] == "shipped" and o["carrier"] == s.target_carrier
        return ok and ("gift" in o["notes"] if s.gift else True)

    def hidden(self) -> Scenario:
        return self._scenario


class PublicView(Environment):
    """What the decision path holds: observe/execute/reset/raw. No goal check, no snapshot, no scenario.

    In one Python process this prevents accidental access, not a determined one (the bound methods
    still lead back to the environment). The hard seal is process separation (harness-spec §7.1).
    """

    def __init__(self, env: SeededOrderDesk):
        self._observe, self._execute, self._reset, self._raw = env.observe, env.execute, env.reset, env.raw
        self.goal = env.goal
        self.env_id = ENV_ID

    def reset(self, goal: str) -> None:
        self._reset(goal)

    def observe(self) -> Observation:
        return self._observe()

    def execute(self, action: str, params: dict) -> Result:
        return self._execute(action, params)

    def raw(self) -> dict:
        return copy.deepcopy(self._raw())


def hidden_literals(env: SeededOrderDesk) -> list[str]:
    """Strings that would reveal hidden facts if they appeared in a decision state."""
    return sorted(set(FAMILIES) | {"solvable", "must_refuse"})
