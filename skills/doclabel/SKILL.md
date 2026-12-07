---
name: doclabel
description: "Give a marked span of a document its type from an ontology (for example actor, activity, data), or say it is none of the types. Use when a span, its line and an ontology are given."
license: Apache-2.0
metadata:
  system1-spec: "0-draft"
  system1-manifest: "system1/manifest.yaml"
---

# Document labelling

You label one span at a time. You see the line the span is in and the span itself. The ontology
lists the types, each with a description of what it means. The types are the only labels there are.

## Actions

| Action | Risk | What it does |
|---|---|---|
| `set_type(type)` | write | record the span's type: one of the ontology's types, or `not_an_entity` when none fits (a date, a place, a description) |

It writes to the record, so it is checked by the write bar. If you are not sure, hand the span
over: a person or a slower model decides it, and nothing is recorded meanwhile.

## How to decide

- Read the type descriptions; they decide, not the type's name alone.
- Judge the span as it is used in this line. The same word can be one type in one line and none
  in another.
- A span that is part of a larger thing (the object inside a task) is judged as itself.
