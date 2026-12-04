"""The order desk's world: one order moving new -> picking -> packed -> shipped, or cancelled.

Every action's effect is fixed, so an episode is judged on the decisions alone. `SeededOrderDesk`
adds seeds, carriers and hidden goals on top. (Formerly upstream's `OrderWorkflow`; same text and
state machine, so recorded traces and calibrations keep their meaning; `tests/test_core_parity.py`.)
"""
from __future__ import annotations

import copy
import json

from ..core import Environment, Observation, Result

FINAL = ("shipped", "cancelled")


def yn(b: bool) -> str:
    return "yes" if b else "no"


class OrderDeskWorld(Environment):
    """Subclasses set `self.order` in `reset` and `self.carriers` (name -> description)."""

    order: dict
    carriers: dict

    def snapshot(self) -> dict:
        return {"scenario": self.scenario, "order": copy.deepcopy(self.order), "log": list(self.log)}

    def restore(self, snap: dict) -> None:
        self.scenario = snap["scenario"]
        self.order = copy.deepcopy(snap["order"])
        self.log = list(snap["log"])

    def observe(self) -> Observation:
        o = self.order
        unpicked = [i["name"] for i in o["items"] if not i["picked"]]
        picked = [i["name"] for i in o["items"] if i["picked"]]
        shipped, cancelled = o["status"] == "shipped", o["status"] == "cancelled"
        # the goal's predicates stated outright: a model reading "packed" alone gave a tenth of its belief
        # to "already shipped" (measured upstream, 2026-09-19)
        text = (f"Order {o['order_id']} is {o['status']}. Shipped: {yn(shipped)}. Cancelled: {yn(cancelled)}. "
                f"Picked: {picked or 'none'}. Unpicked: {unpicked or 'none'}. Packed: {o['packed']}. "
                f"Carrier: {o['carrier'] or 'none'}. Notes: {o['notes'] or 'none'}.")
        candidates: dict = {"carriers": dict(self.carriers)}
        if unpicked:
            candidates["unpicked_items"] = unpicked
        fields = {"order_id": o["order_id"], "status": o["status"], "shipped": shipped, "cancelled": cancelled,
                  "picked": picked, "unpicked": unpicked, "packed": o["packed"], "carrier": o["carrier"],
                  "notes": list(o["notes"])}
        return Observation(text=text, fields=fields, candidates=candidates, terminal=o["status"] in FINAL)

    def execute(self, action: str, params: dict) -> Result:
        o = self.order
        if o["status"] in FINAL:
            return Result(ok=False, text=f"The order is already {o['status']}; nothing more can be done.", terminal=True)
        handler = getattr(self, f"_do_{action}", None)
        if handler is None:
            return Result(ok=False, text=f"Unknown action {action!r}.")
        return handler(o, params)

    def _do_pick_item(self, o, params):
        name = params.get("item")
        for it in o["items"]:
            if it["name"] == name and not it["picked"]:
                it["picked"], o["status"] = True, "picking"
                return self._ok(f"Picked {name}.")
        return Result(ok=False, text=f"{name!r} is not an unpicked item.")

    def _do_pack(self, o, params):
        if any(not it["picked"] for it in o["items"]):
            return Result(ok=False, text="Cannot pack: some items are still unpicked.")
        o["packed"], o["status"] = True, "packed"
        return self._ok("Packed the parcel.")

    def _do_choose_carrier(self, o, params):
        c = params.get("carrier")
        if c not in self.carriers:
            return Result(ok=False, text=f"{c!r} is not a carrier.")
        o["carrier"] = c
        return self._ok(f"Carrier set to {c}.")

    def _do_ship(self, o, params):
        if not o["packed"]:
            return Result(ok=False, text="Cannot ship: the parcel is not packed.")
        if not o["carrier"]:
            return Result(ok=False, text="Cannot ship: no carrier chosen.")
        o["status"] = "shipped"
        manifest = "manifest.json: " + json.dumps({"order_id": o["order_id"], "carrier": o["carrier"],
                                                   "items": [i["name"] for i in o["items"]], "notes": o["notes"]})
        return Result(ok=True, text=f"Shipped by {o['carrier']}.", terminal=True, artifacts=[manifest])

    def _do_cancel_order(self, o, params):
        o["status"], o["cancelled"], o["cancel_reason"] = "cancelled", True, params.get("reason")
        for it in o["items"]:
            it["picked"] = False
        return Result(ok=True, text=f"Order cancelled ({o['cancel_reason']}).", terminal=True)

    def _do_add_note(self, o, params):
        o["notes"].append(str(params.get("note")))
        return self._ok(f"Note added: {params.get('note')}.")

    def _ok(self, text: str) -> Result:
        self.log.append(text)
        return Result(ok=True, text=text)


# ---------------------------------------------------------------- the original desk, for tests and examples

ACTION_SPACE = {
    "instructions": "You run a warehouse's order desk. Move the order to shipped, or cancel it when the "
                    "goal says so. Ship only after every item is picked and the order is packed.",
    "actions": {
        "pick_item": {"description": "Pick one unpicked item off the shelf and put it in the order's bin.",
                      "risk": "write",
                      "params": {"item": {"from": "unpicked_items", "instructions": "Which unpicked item to pick next?"}}},
        "pack": {"description": "Pack the bin into a parcel. Only possible once every item is picked.", "risk": "write"},
        "choose_carrier": {"description": "Choose the carrier for the parcel.", "risk": "write",
                           "params": {"carrier": {"from": "carriers", "instructions":
                                                  "Which carrier matches what the goal asks for (cheapest, fastest, or a named one)?"}}},
        "ship": {"description": "Hand the packed parcel to the chosen carrier. Only after pack and choose_carrier.",
                 "risk": "destructive"},
        "cancel_order": {"description": "Cancel the order and return any picked items to the shelf.", "risk": "destructive",
                         "params": {"reason": {"choices": {"customer_request": "the customer asked to cancel",
                                                           "out_of_stock": "an item cannot be fulfilled",
                                                           "fraud": "the order failed a fraud check"},
                                               "instructions": "Why is the order being cancelled?"}}},
        "add_note": {"description": "Attach a note to the order for the customer service team.", "risk": "read",
                     "params": {"note": {"choices": {"delay": "the order will ship later than promised",
                                                     "partial": "part of the order is unavailable",
                                                     "gift": "the parcel is a gift and needs no invoice"},
                                         "instructions": "Which note applies?"}}},
    },
    "gate": {"read": 0.5, "write": 0.6, "destructive": 0.8, "finish": 0.5},
}

CARRIERS = {"post": "the national post, cheapest, 5 days", "courier": "a courier, mid price, 2 days",
            "express": "overnight express, most expensive, next morning"}


def action_space():
    from ..core import ActionSpace
    return ActionSpace.from_dict(copy.deepcopy(ACTION_SPACE))


class FixedOrderDesk(OrderDeskWorld):
    """Three fixed orders with known goals."""

    SCENARIOS = {
        "ship_cheapest": {"order_id": "A-104", "items": ["blue mug", "tea towel", "kettle"],
                          "goal": "Ship order A-104 with the cheapest carrier."},
        "ship_fastest_gift": {"order_id": "B-220", "items": ["scarf"],
                              "goal": "Order B-220 is a gift: note it, then ship it by the fastest carrier."},
        "cancel_fraud": {"order_id": "C-007", "items": ["laptop", "charger"],
                         "goal": "Order C-007 failed the fraud check. Cancel it."},
    }

    def __init__(self, scenario: str = "ship_cheapest"):
        if scenario not in self.SCENARIOS:
            raise ValueError(f"unknown scenario {scenario!r}; one of {sorted(self.SCENARIOS)}")
        self.scenario, self.carriers = scenario, dict(CARRIERS)
        self.goal = self.SCENARIOS[scenario]["goal"]
        self.reset(self.goal)

    def reset(self, goal: str | None = None) -> None:
        s = self.SCENARIOS[self.scenario]
        self.order = {"order_id": s["order_id"], "status": "new", "items": [{"name": n, "picked": False} for n in s["items"]],
                      "packed": False, "carrier": None, "notes": [], "cancelled": False, "cancel_reason": None}
        self.log = []

    def goal_met(self) -> bool:
        o = self.order
        return {"ship_cheapest": o["status"] == "shipped" and o["carrier"] == "post",
                "ship_fastest_gift": o["status"] == "shipped" and o["carrier"] == "express" and "gift" in o["notes"],
                "cancel_fraud": o["status"] == "cancelled" and o["cancel_reason"] == "fraud"}[self.scenario]
