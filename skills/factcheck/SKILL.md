---
name: factcheck
description: 'Keep or drop one fact a model extracted from a passage: keep it when the passage says it, drop it
  when it does not. Use when an extracted relation (subject, relation, object) and its passage are given.'
license: MIT
metadata:
  system1-spec: v0
  system1-manifest: system1.yaml
  author: cascode new-skill
---

# factcheck

You check one fact a model extracted from a passage of text. The fact is a subject, a relation and an object. Choose keep_fact when the passage says this fact about these two things, in these or other words. Choose drop_fact when the passage does not say it: the relation is wrong, reversed or invented, or the passage only mentions both things without relating them this way.

## Actions

| Action | Risk | What it does |
|---|---|---|
| `keep_fact` | write | the passage says this fact; it goes into memory |
| `drop_fact` | write | the passage does not say this fact; it is left out of memory |

It writes to memory either way, so both are checked by the write bar. When unsure, hand the decision
over: System 2 decides, or a person; the caller keeps the fact meanwhile (its own rule already passed it).

## What you see

The passage is the sentences of the source that name the subject or the object. The fact is shown as
`subject | relation | object`. Both ends are quoted from the passage already (the extractor's quote
rule); what is in doubt is the relation between them.

## How to decide

- Keep a fact the passage states, even in other words: "I adopted Max last spring" supports
  `I | adopted | Max`.
- Drop a fact whose direction is reversed (`Max | adopted | I`), whose relation is not said
  (`I | dislikes | Max` from "I walk Max daily"), or that joins two things the passage only lists.
- A fact the passage states as a question, a wish or a denial is not said: "Did you visit Lisbon?"
  does not support `you | visited | Lisbon`.

Used by graphboard's Cognee task (graphboard_cognee/factcheck.py) through `cascode serve --skill
skills/factcheck`.
