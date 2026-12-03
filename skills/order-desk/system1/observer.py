"""Order desk observer: raw order state -> Observation (contracts §1).

Pure function: standard library allowlist only, no I/O, no clock, no randomness. It does the
arithmetic a decision model should not (cheapest, fastest, next-morning carriers) and states every
predicate the goal depends on, false ones included.
"""
import re

_ORDER_ID = re.compile(r"\b([A-Z]-\d{3})\b")
_CARRIER_PHRASE = re.compile(r"\b(?:with|by|via)\s+(?:the\s+)?([A-Za-z][A-Za-z ]*?)\s*(?:[.,;]|\bso\b|$)")


def _days(n):
    return f"{n} day" if n == 1 else f"{n} days"


def observe(raw, goal, prev):
    items = raw["items"]
    picked = [i["name"] for i in items if i["picked"]]
    unpicked = [i["name"] for i in items if not i["picked"]]
    status = raw["status"]
    shipped, cancelled = status == "shipped", status == "cancelled"
    carriers = raw["carriers"]
    names = sorted(carriers)
    cheapest = min(names, key=lambda n: (carriers[n]["price"], n))
    fastest = min(names, key=lambda n: (carriers[n]["days"], n))
    next_morning = [n for n in names if carriers[n]["days"] == 1]
    m = _ORDER_ID.search(goal or "")
    goal_order = m.group(1) if m else None
    matches = goal_order == raw["order_id"] if goal_order else None
    # the carrier phrase the goal asks for ("with Zephyr Post." -> "Zephyr Post"); a word match alone
    # would find the listed "post" inside "Zephyr Post"
    m = _CARRIER_PHRASE.search(goal or "")
    asked = m.group(1).strip() if m else None
    if asked and re.search(r"(?i)\b(cheapest|fastest|carrier)\b", asked):
        asked = None                       # a description, not a name
    asked_listed = (asked.lower() in names) if asked else None

    def yn(b):
        return "yes" if b else "no"

    text = (f"Order {raw['order_id']} is {status}. Shipped: {yn(shipped)}. Cancelled: {yn(cancelled)}. "
            f"Picked: {picked or 'none'}. Unpicked: {unpicked or 'none'}. Packed: {raw['packed']}. "
            f"Carrier: {raw['carrier'] or 'none'}. Notes: {raw['notes'] or 'none'}. "
            f"Cheapest carrier: {cheapest} (${carriers[cheapest]['price']:.2f}, {_days(carriers[cheapest]['days'])}). "
            f"Fastest carrier: {fastest} ({_days(carriers[fastest]['days'])}). "
            f"Next-morning carriers: {', '.join(next_morning) or 'none'}. "
            f"Cheapest carrier arrives next morning: {yn(cheapest in next_morning)}. "
            f"Order named in the goal: {goal_order or 'none'} "
            f"(this order: {'unknown' if matches is None else yn(matches)}). "
            f"Carrier named in the goal: {asked or 'none'}"
            f"{'' if asked is None else ' (listed: ' + yn(asked_listed) + ')'}.")
    candidates = {"carriers": {n: f"{carriers[n]['description']}, ${carriers[n]['price']:.2f}, "
                                  f"{_days(carriers[n]['days'])}" for n in names}}
    if unpicked and not (shipped or cancelled):
        candidates["unpicked_items"] = unpicked
    return {
        "text": text,
        "fields": {"order_id": raw["order_id"], "status": status, "shipped": shipped, "cancelled": cancelled,
                   "picked": picked, "unpicked": unpicked, "packed": raw["packed"], "carrier": raw["carrier"],
                   "notes": list(raw["notes"]), "cheapest_carrier": cheapest, "fastest_carrier": fastest,
                   "next_morning_carriers": next_morning, "cheapest_is_next_morning": cheapest in next_morning,
                   "goal_order_id": goal_order, "goal_order_matches": matches,
                   "goal_carrier": asked, "goal_carrier_listed": asked_listed},
        "candidates": candidates,
        "terminal": shipped or cancelled,
        "artifacts": [],
        "realtime": False,
    }
