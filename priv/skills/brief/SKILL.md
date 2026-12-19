---
name: brief
description: "Write the brief a sub-agent starts from. Use before every delegate call."
license: MIT
---

# Brief

The sub-agent starts with an empty context and sees only what you write. Give it, in this order and in under 300 words:

1. **Goal:** one sentence saying what is true when the work is done.
2. **Where:** the repository, files or sources, by exact name.
3. **Known:** facts it would otherwise look up again, each with where it came from.
4. **Limits:** what it must not change or do.
5. **Done when:** the check it runs itself before it reports.
6. **Report:** what to send back.

Leave out how to do the work, unless the owner asked for a certain way. If you cannot write the goal or the check, ask
the owner one question instead of delegating.
