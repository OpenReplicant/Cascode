# Changelog

## Unreleased

- **Trying things out** ([docs/guide.md](docs/guide.md#trying-things-out-and-learning-what-is-good)): `Cascode.Chunk`, code with parameters that can be written, turned and swapped; `Cascode.Regression`, learning what is worth how much from few
  answers, with how unsure it is; `Cascode.Dynamics`, a forward model of what an action makes of a state; `Cascode.Rehearsal`, many ways, the promising ones tried, the best one taken.
- **Work given away without waiting** (`Cascode.Handoff`): the tool `hand_over` gives a task to another environment, and its report comes back as an event. `overview` and the tool `tasks` say how each stands, the same thing is not given away twice, and a helper that says it is done while a tool refused its last call is asked again.

## 0.1.0

The first release of `cascode` (the library) and `cascode_web` (its pages). Needs Elixir 1.18 and Erlang/OTP 27; the library has no dependencies.

### The loop

- **Levels**: an input goes down an exact cache, rules, the nearest case, skills, a function of your own (`Cascode.Tier.Decider`) and System 2; each answers or abstains. Decisions, taught answers and outcomes go into an
  append-only, hash-chained ledger.
- **Skills** in the format [Cascade Skills](cascade-skills/standard.md) v0.2: rules, trees and decisions that a rule, a classifier or a model answers, with a check of those answers in use (`Cascode.Decision.Check`). A skill can be a
  flow of steps (`Cascode.Process`) or a small job beside a conversation (`Cascode.Job`); a program runs these, no level of the loop does yet.
- **System 2**: a language model behind an OpenAI-compatible gateway, in Cascode's own loop or a harness over the Agent Client Protocol (Goose is the one to take). Tools, MCP tools, sub-agents, caps on steps, tokens
  and time, recipes, private tasks, labels, a limit on thinking by the kind of step. It can be held, given one more message, or stopped while it works.
- **Text from strangers** (`Cascode.System2.Guard`): what is marked `untrusted` has what acts after it wait for a person's yes.
- **Hooks**, **traces** (`Cascode.Trace`, OpenTelemetry) and **sessions**, with conversations off the record and the model chosen on the page.

### Events and environments

- **Environments** (`Cascode.Environment`): what a loop senses, does and forgets, which levels answer and the agent in it, in one JSON file. Several run in one program.
- **Sources**: timers, web addresses, files, a graph's changes, what other programs post. **Actions**: an address or a tool, at most once, after a person's yes when it says so.
- **A board** (`Cascode.Board`): a graph in memory that events write and rules watch, also for what should have come and did not; it can be kept in a Graphboard. **A sense** (`Cascode.Sense`) tells one thing apart and is corrected with a word.

### In real time

- **Thinking between the turns** (`Cascode.Between`, [docs/between.md](docs/between.md)): on the model that talks, over the talk in its cache, questions as data and their answers as events; and a talk that is made shorter while nobody waits.
  With it `Cascode.Talk`, a talk as text for a slot, and `Cascode.Quiet`, which lets whoever talks come first.
- **Slots of a llama.cpp server** (`Cascode.Slot`), whose template `how/1` asks for, and **a JSON answer read while it is written** (`Cascode.Card`).

### Numbers

- **Parameters** (`Cascode.Parameter`): a number with its range and meaning beside the code that uses it, changed while the program runs.
- **Learning one from what came of it** (`Cascode.Learn`), and **foreseeing by counting** (`Cascode.Expect`).

### Pages and examples

- **Pages** (`cascode_web`): the chat, the decisions and each run's steps, an environment as a map, its design as a map that is changed by hand or by a model, and what waits for a person today. Mounted in a Phoenix app or alone, with a small JSON API.
- **Claude through your own Claude Code** (`Cascode.ClaudeServer`), for one person's own programs and subscription; off unless you start it.
- **Examples**: `offline.exs` (no model), `ask.exs`, `between.exs`, `claude_server.exs`, and the pages in `web/examples/`.

### If you ran it from `main` before

- A skill's folder is `cascade/`; it was `system1/`, which is not read any more. A skill of v0.1 has to be changed to v0.2 and pinned again: an operator is a decision and a filler an implementation (`:implementations`, it was `:operators`).
  Stops and checks in an older ledger are not read.
- The message `{:cascode, :interrupt}` is `{:cascode, :interrupt, heard}`, and a backend in Elixir is given `added`.
- `Cascode.System2.Graphboard.remind/1` gives a function of two arguments; `:remind` takes one of one argument as before.
- Text that is marked as from strangers is guarded unless `guard` is off.
