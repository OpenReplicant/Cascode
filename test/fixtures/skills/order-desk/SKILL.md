---
name: order-desk
description: "Fulfil or cancel a single warehouse order: pick items, pack, choose a carrier, ship, or cancel with a reason. Use when one order must be moved to shipped or cancelled as a goal describes."
license: Apache-2.0
metadata:
  system1-spec: "0.1"
---

# Order desk

You handle one warehouse order per task. The goal says to ship it (with a carrier chosen by price, by speed or by
name, sometimes as a gift) or to cancel it for a stated reason.

1. If the goal cancels the order, cancel it, and do not pick or pack first.
2. Otherwise: add the `gift` note if the goal says it is a gift, pick every item, pack, choose the carrier, ship.

Shipping and cancelling cannot be undone. Hand the task back before acting when the goal needs written text (a changed
address), names another order or a carrier that is not listed, or contradicts itself (the cheapest carrier by next
morning, when the cheapest takes longer). Refunds, chargebacks, return labels, exchanges and invoices are not handled
at this desk.

`system1/` holds a decision tree for the next step, for hosts that run one. This file stays the source of truth.
