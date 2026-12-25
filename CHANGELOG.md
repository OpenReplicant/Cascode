# Changelog

## 0.1.0

The first tagged release of `cascode` (the library) and `cascode_web` (its pages).

- **The loop**: an input goes down the levels (exact cache, rule match, nearest case, skills, System 2, abstain); each
  answers or abstains. Decisions, taught answers and outcomes go into an append-only, hash-chained ledger.
- **Skills**: the [System 1 skill standard v0.1](s1-specs/skill-standard.md), with rules, trees and operators that a
  rule, a classifier or a model fills, and a check of an operator's answers in use.
- **System 2**: a language model behind an OpenAI-compatible gateway, in Cascode's own loop or a harness over the Agent
  Client Protocol; tools, MCP tools, sub-agents, caps on steps, tokens and time, recipes, private tasks, labels.
- **Hooks**, **sessions**, events from other sources, a source that follows a graph's changes, memory in Graphboard or
  Cognee, and a picture of what is active now.
- **Pages**: a chat, the decisions and each run's steps, mounted in a Phoenix app or alone, with a small JSON API.
- **Examples**: `examples/offline.exs` (no model), `examples/ask.exs`, `web/examples/page.exs`.

Needs Elixir 1.18 and Erlang/OTP 27.
