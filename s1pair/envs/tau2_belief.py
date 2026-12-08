"""A belief state for τ² retail (plan §2d, step 2; the user, 2026-12-07) [P].

Facts the next write depends on, kept across steps instead of re-read from the transcript each time. This first part
holds the facts that come from tool results; those are certain (probability 1), since the database said so. Facts
from the customer's words (which item they mean, whether they confirmed) are uncertain and come later, from the
decision model's calibrated answers.

It reads only the public transcript (tool results and the agent's own calls): never the task, gold actions or reward.

Shown to System 1 and System 2 as the observation field `belief`:
  identity        "verified: <user_id>" once a lookup by name/zip or email returned a user, else "unknown"
  orders          order id -> "<status>; items <item_id>=<name> <options>, ...; paid <payment ids>"
  payment_methods the user's payment method ids, once the user's details are known
  products        product id -> number of available variants, once its details are known
  to_look_up      orders the conversation names whose details are not known yet
  answered        calls whose results are already in the transcript (asking again yields nothing new)
"""
from __future__ import annotations

import json
import re

CALL = re.compile(r"^assistant: (\w+)\((\{.*\})\)$")
ORDER = re.compile(r"#W\d{7}")


def _json(text: str):
    try:
        return json.loads(text)
    except (json.JSONDecodeError, TypeError):
        return None


class BeliefState:
    def __init__(self) -> None:
        self.user_id: str | None = None
        self.orders: dict[str, dict] = {}
        self.payment_methods: list[str] = []
        self.products: dict[str, int] = {}
        self.answered: list[str] = []
        self.mentioned: list[str] = []

    @classmethod
    def from_turns(cls, turns: list[str]) -> "BeliefState":
        b = cls()
        pending = None
        for line in turns:
            for oid in ORDER.findall(line):
                if oid not in b.mentioned:
                    b.mentioned.append(oid)
            m = CALL.match(line.strip())
            if m:
                pending = (m.group(1), _json(m.group(2)) or {})
                continue
            if line.startswith("tool:") and pending:
                b.update(pending[0], pending[1], line[len("tool:"):].strip())
                pending = None
        return b

    def update(self, action: str, args: dict, result: str) -> None:
        if result.startswith("Error"):
            return
        call = f"{action}({json.dumps(args, sort_keys=True)})"
        if call not in self.answered:
            self.answered.append(call)
        data = _json(result)
        if action in ("find_user_id_by_name_zip", "find_user_id_by_email"):
            self.user_id = (data if isinstance(data, str) else result).strip('"')
        elif isinstance(data, dict) and "order_id" in data and "items" in data:    # details, or a write's result
            self.orders[data["order_id"]] = {
                "status": data.get("status"),
                "items": [(i.get("item_id"), i.get("name"), i.get("options") or {}) for i in data.get("items") or []],
                "paid": [p.get("payment_method_id") for p in data.get("payment_history") or []]}
        elif action == "get_user_details" and isinstance(data, dict):
            self.payment_methods = sorted((data.get("payment_methods") or {}).keys())
            for oid in data.get("orders") or []:
                if oid not in self.mentioned:
                    self.mentioned.append(oid)
        elif action == "get_product_details" and isinstance(data, dict):
            self.products[data.get("product_id", args.get("product_id"))] = sum(
                1 for v in (data.get("variants") or {}).values() if v.get("available"))

    def view(self) -> dict:
        def order(o):
            items = ", ".join(f"{iid}={name} " + "/".join(str(v) for v in opts.values()) for iid, name, opts in o["items"])
            return f"{o['status']}; items {items}; paid {', '.join(p for p in o['paid'] if p) or '?'}"
        return {"identity": f"verified: {self.user_id}" if self.user_id else "unknown",
                "orders": {k: order(v) for k, v in self.orders.items()},
                "payment_methods": self.payment_methods,
                "products": {k: f"{n} available variants" for k, n in self.products.items()},
                "to_look_up": [o for o in self.mentioned if o not in self.orders],
                "answered": self.answered[-12:]}
