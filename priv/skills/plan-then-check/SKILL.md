---
name: plan-then-check
description: "Plan work that takes several steps, and check each one. Use when a task needs more than two tool calls or more than one sub-agent."
license: MIT
---

# Plan, then check

1. Write down what is true when the task is done, and how you will see that it is.
2. List the steps, five at most. Give each its own check: a test, a file that exists, a figure that matches.
3. Take one step, then look at its check. Go on only if it passed.
4. If a check fails, find out why before you try again. After two failed tries at one step, stop and report.
5. At the end, run the check from step 1 yourself. A sub-agent saying it is done is not a check.

Ask the owner before any step that cannot be undone or that others will see.
