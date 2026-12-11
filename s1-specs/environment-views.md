# Environment views: the contract a view renders [P]

Status: **proposal** (plan.md, "Proposals 2026-12-10" (d)). Nothing here is decided. The first consumer is Substrate's
desktop (Substrate `docs/environment-views.md`, branch `claude/environment-views`), which implements the parts marked
**built there**; the rest is the shape the plan names, written down so views and environments agree on it.

## 1. What an environment declares

One record per environment, readable without running it. Field groups follow the plan's list.

| Group | Fields | Notes |
|---|---|---|
| identity | `id`, `title`, `kind` (`agent`, `subagent`, `product`, `task`), `parent` | a sub-agent's parent is the agent that started it. **Built there.** |
| streams | `streams`: named event streams, each with its schema (`event.v1` by default) | observers, encoders and serializers are named here, never inlined |
| actors | `actors`: who may act (agent, sub-agents, `person`, monitors), and through which model and cascade | a person is an actor like any other |
| feedback and reward | `feedback`: what may be said about an event (outcome, label, rating) and who may say it | reward, `goal_met`, labels and held-out values never reach a decision (this harness's rule) |
| objects and actions | `tools`, `mcp`, `actions`: what can be done, each with its gate | |
| context control | what enters an actor's context, and what is kept out | |
| objective and termination | `objective`, `ends_when` | the episode profile of plan §6 |
| memory and state | where state lives, and whether a view may read it | |
| budget | calls, tokens, money, wall-clock | |
| permissions and boundary | `can`: `{observe, message, stop, act, feedback}` for a person; the gate for each act | **built there** for observe, message, stop |
| ledger and audit | where every act is recorded | operator-owned |
| escalation | to whom, when (System 2, a person) | |
| clock | real time, steps or turns | |
| views | `views`: `{id: ui://...}` and who owns each (`agent`, `person`, `operator`), locked or not | |

## 2. The stream

Append-only records, `event.v1`-shaped (`docs/integrations/morphogen-live-monitor.md`): `schema`, `at`, `source`
(`environment:<id>`), plus `environment`, `seq` (monotonic per server), `kind`, `who` (`person`, `agent`, `subagent`,
`environment`, a monitor) and `text`, with kind-specific fields. Kinds the first consumer emits: `message`, `tool_call`,
`tool_result`, `subagent_started`, `subagent_finished`, `result`, `denied`, `refused`, `stopped`, `turn_end`, `error`,
`status`. **Built there.**

## 3. Rules

1. **Views render the stream and are never a source of truth.** A view keeps nothing that is not in the stream or the
   environment's own state.
2. **One gate for everyone.** A person's message, action or feedback goes through the same gate as an agent's, and is
   recorded in the same stream; a refusal is an event too. **Built there** for messages and stop.
3. **Ownership.** An agent may change its own views and preference views; the judge, ledger and audit views are the
   operator's and locked. A view change is versioned like a skill (a commit, judged where a judge applies).
4. **Packaging.** A view is an MCP Apps `ui://` resource of the environment's own MCP server [U: the candidate the plan
   names; the first consumer uses it]. A server lists its environments with a read-only `environments` tool; a view
   opens on a read-only tool with `{environment: id}`; the stream and a person's acts are view-only tools.

## 4. Open questions

- Whether `feedback` events may become Cascode outcomes directly (`record_outcome`) or only through a person's
  confirmation in the view.
- How a locked view is enforced: by the host refusing a change, or by the server serving it from an operator-owned
  folder.
- Whether sub-agents of a Claude Code agent can ever take a message (today: observe only).
