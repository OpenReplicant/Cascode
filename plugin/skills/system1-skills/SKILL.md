---
name: system1-skills
description: "Grow fast, calibrated System 1 skills for decisions that keep coming up in a conversation or a job, using the cascode MCP server (skills, new_skill, decide, recent_decisions, record_outcome, refit). Use when the same kind of choice recurs (routing, labelling, triage, approving), when a decision should get cheaper and faster over time, or when the person asks the agent to learn a task."
license: Apache-2.0
metadata:
  standard: "system1-skills v0 (../system1-skills/docs/standard.md)"
---

# System 1 skills

You can make yourself faster at decisions that repeat. A **System 1 skill** is a folder (SKILL.md and system1.yaml, the system1-skills v0 layout) that a
small local decision model answers in under a second. A larger model (System 2) answers what the small one cannot,
and a person answers what neither should. Each answer a person or a check confirms is an **outcome**. Outcomes
recalibrate the skill, so the small model takes over the decisions it is reliably right on.

## When to grow a skill

- The same kind of choice has come up two or three times: the same question, different details, a small set of
  options.
- The choice can be stated as one action with options (route to a team, label a span, approve or hold) and a risk:
  `read` (only looks), `write` (records or changes something), `destructive` (cannot be undone).
- Not for one-off questions, open-ended writing or anything with no fixed options.

## The loop

1. `skills`: see what you already have. Reuse a skill before making a new one.
2. `new_skill`: name it (lowercase-hyphenated) and say what it decides and when. Write the instructions a careful
   newcomer would need: what each option means and the boundary cases. Give the action, its risk and `options: true`.
3. `decide`: pass the situation in plain text and the options. The reply says who decided:
   - `s1` (the small model, confident enough);
   - `s2` (the larger model);
   - `held`: ask the person. That is normal, like a newcomer asking for help. It is how the skill learns.
4. Act on the decision only if it fits what you know. The harness decides; you act.
5. `record_outcome`: whenever the person tells you what was right, record it with the `episode_id` from `decide`.
   Each episode takes one outcome; do not record your own guesses.
   **When the person refers to an earlier decision** ("that skill", "those two were right"), do not rely on your
   memory or this conversation: call `skills` to find the skill, then `recent_decisions` for its latest decisions
   and their `episode_id`s (it also shows which already have an outcome).
6. `refit`: after a batch of outcomes (dozens, not one), refit. Thresholds of 1.01 mean "not trusted yet at this
   risk": keep recording outcomes. `in_use: false` means the operator has not set the signing key, so the fit is
   written but not used.
7. `skill`: watch how often System 1 was right on outcomes. When a skill keeps being wrong in one kind of case, fix
   its instructions or split it into two skills.

## Rules

- Outcomes come from the person or a real check, never from your own guess. A skill never grades itself.
- Keep labels, rewards and the right answers out of `situation`: the decision must be made from what is known at
  the time.
- A change that should be kept (new instructions, a split, a new artifact) is judged on cases it never saw, by the
  judge (Morphogen), not by the agent that made it.
