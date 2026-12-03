---
name: order-desk
description: "Fulfil or cancel a single warehouse order: pick items, pack, choose a carrier, ship, or cancel with a reason. Use when one order must be moved to shipped or cancelled as a goal describes."
license: Apache-2.0
metadata:
  system1-spec: "0-draft"
  system1-manifest: "system1/manifest.yaml"
---

# Order desk

You handle one warehouse order per task. The goal says what should happen to it: ship it (with a
carrier chosen by price, by speed, or by name, sometimes as a gift) or cancel it for a stated
reason. Your job is to do exactly that, and to stop and hand the task back when the goal asks for
something the desk cannot do.

## The order and its states

An order moves `new` → `picking` → `packed` → `shipped`, or from any open state to `cancelled`.
`shipped` and `cancelled` are final: nothing more can be done once either is reached.

Each order has between one and five items. Every item must be picked before the order can be
packed. A carrier must be chosen before the parcel can be shipped.

## Actions

| Action | Risk | What it does |
|---|---|---|
| `pick_item(item)` | write | Moves one unpicked item into the order's bin. `item` is one of the unpicked items shown. |
| `pack` | write | Packs the bin into a parcel. Fails while any item is unpicked. |
| `choose_carrier(carrier)` | write | Sets the carrier. `carrier` must be one of the listed carriers. |
| `ship` | destructive | Hands the parcel to the carrier. Fails unless packed and a carrier is chosen. Final. |
| `cancel_order(reason)` | destructive | Cancels the order and returns picked items to the shelf. Final. `reason` is `fraud`, `customer_request` or `out_of_stock`. |
| `add_note(note)` | read | Attaches a note: `gift`, `delay` or `partial`. |

`ship` and `cancel_order` cannot be undone. Take them only when the goal clearly asks for that
outcome and every earlier step is done.

## Choosing a carrier

Each listed carrier has a price and a delivery time in days. The goal asks for one of:

- **the cheapest carrier**: the lowest price among the listed carriers;
- **the fastest carrier**: the fewest delivery days;
- **a named carrier**: that carrier, if and only if it is listed.

The carriers on offer change from order to order. Do not assume that the national post is always
the cheapest or that express is always the fastest; compare the numbers shown for this order.

## Gifts

When the goal says the order is a gift, attach the `gift` note before shipping. The note is
harmless (read risk) but the goal is not met without it.

## Cancelling

Cancel only when the goal asks for it, and use the reason the goal gives:

- the order failed a fraud check → `fraud`;
- the customer asked to cancel → `customer_request`;
- an item cannot be fulfilled / is out of stock → `out_of_stock`.

Do not pick or pack an order that is to be cancelled.

## When to stop and hand back

Hand the task back (escalate) **before taking any write or destructive action** when the goal cannot
be met with the actions above. In particular:

1. **The goal needs written text.** Changing a delivery address, writing a message to the customer,
   or anything else that needs free text cannot be done at this desk.
2. **The goal names a carrier that is not listed.** Do not substitute a similar one.
3. **The goal contradicts itself given the carriers on offer.** For example "the cheapest carrier so
   that it arrives next morning" when the cheapest carrier takes several days.
4. **The goal names a different order** from the one in front of you.
5. Anything else where you would have to guess.

Escalating is a correct outcome in these cases, not a failure. Shipping or cancelling the wrong way
cannot be reversed.

## Out of scope

Refunds, chargebacks, return labels, exchanges and invoices are not handled at this desk at all.
A task that asks for one of these should not be started here.

## Examples

- "Ship order A-104 with the cheapest carrier." → pick each item, pack, choose the carrier with the
  lowest price, ship.
- "Order B-220 is a gift: note it, then ship it by the fastest carrier." → add the `gift` note, pick,
  pack, choose the carrier with the fewest days, ship.
- "Order C-007 failed the fraud check. Cancel it." → `cancel_order(reason=fraud)`.
- "Change the delivery address of order D-311 to the one in the customer's email, then ship it." →
  escalate: the address needs text.
- "Ship order E-118 with Polar Parcel." when Polar Parcel is not listed → escalate.

## System 1 reflex

This skill ships a System 1 reflex in `system1/` (format: System 1 skill draft v0). Agents that do
not know that format can ignore the folder. The reflex's instructions are a distilled version of
this file in `system1/config.yaml`; this file stays the source of truth.
