---
name: propose-capability
description: "Propose what would let the assistant do a kind of work it cannot do well. Use when no skill, tool or recipe covers a request, or when the same kind of work keeps failing."
license: MIT
---

# Propose a capability

1. Call `find_tools` with what the tool should do. If something fits, use it: there is no gap.
2. Look in the `ledger` for how often this came up and how it went. Count it; do not estimate.
3. Choose the smallest of the five kinds that would close the gap:
   - a **skill**: the steps are known, and only need writing down;
   - a **fast-path**: the same decision is made again and again, and rules could make it;
   - a **tool or MCP server** from a catalog: something has to be reached that cannot be now;
   - a **recipe or profile change**: the model, limits or settings do not suit the work;
   - a **new cell** in a blueprint: a part that does not exist has to be built.
4. Call `file_gap` with the kind, the request that showed the gap, the count from the ledger, and the KPIs the addition
   must meet: what is measured, and the number that counts as good enough.

Do not build it yourself, and do not say it will be adopted. The judge and the owner decide that.
