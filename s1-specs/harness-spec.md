# Dual-process harness: System 2 (LLM) paired with System 1 (SystemOneHarness)

Project B. It decides **when** a reflex runs, **how far** to trust it, and **how it improves**.
Shared objects (Observation, Decision, Handoff, Trace, Calibration, Ledger) are defined only in
[contracts.md](contracts.md). The skill format it loads is [skill-spec.md](skill-spec.md) (draft v0).

Tags: **[E]** exists in SystemOneHarness at `e45a20d`, verified in code (paths relative to
`systemone_harness/`); **[P]** proposed, not settled; **[U]** unverified external fact; **[W]**
verified on the web on 2026-12-02.

## 1. Scope

In: a Python package that runs episodes with System 1 alone, System 2 alone, or the pair; hands
off between them; calibrates and audits System 1; detects novelty; labels steps; evaluates behind a
sealed boundary; distills and optimizes skill assets; promotes and demotes learned rungs; runs the
comparison experiment.

Out: see section 12.

## 2. What exists today [E]

Verified by reading the code of SystemOneHarness `e45a20d` (package version 0.4.0 in
`pyproject.toml` and `__init__.py`; the README badge says 0.3.1).

| Piece | Where | What it does | Gap for this project |
|---|---|---|---|
| Loop | `controller.py` | observe → compile → encode → decide → gate → execute → record. Ends: `completed` (goal_reached, finish_insisted, environment_terminal), `incomplete` (max_steps, timeout, no_confident_action, repeated_action, escalation_requested), `failed`, `cancelled`. `run(goal, memory, reset, task_instructions, prior)` can continue a session with earlier steps. | No System 2 call; no hook between gate and execute; single refusals never hand off (streak default 3, `controller.py:34`). |
| Action space | `actions.py` | Finite params only (`choices`, `from` candidates, `flag`, `levels`); 255-option cap; reserved names `finish`, `escalate`, `next_action`, `goal_reached`; risk ∈ read/write/destructive. | none for v0 |
| Encoder | `encoder.py` | state = goal, instructions, observation (summary + fields), last 8 history lines, memory; 24k-token budget with fixed reduction order. | none for v0 |
| Gate | `gate.py` | weakest judgment vs risk threshold; uses `next_action.confidence`, not `probabilities[choice]` (`gate.py:51`). | raw, uncalibrated; guards ignored |
| Providers | `provider.py` | Jev via OpenRouter (`/api/alpha/decisions`) or TypeSafe (`/v1/systemone`), `provider_from_env` reads `OPENROUTER_API_KEY` then `TYPESAFE_API_KEY`; `ScriptProvider`; `RecordedProvider`. | drops `usage.cost` |
| Config | `config.py` | YAML: version, instructions, gate, encoder, tunables, objective, (actions, guards, escalate, two_request via ActionSpace). `--skills` appends whole SKILL.md files, frontmatter included, ≤ 12000 chars. | tunables unread; two_request unread |
| Tools | `tools.py` | MCP tools → actions; `observe`/`reset` protocol tools; risk from `meta.risk`, else annotations; unsupported tools listed with reasons. | `meta.risk` can lower risk |
| MCP env | `envs/mcp.py` | Holds an MCP client (SDK `mcp` 2.x per the code [U]); `reset` tool optional; calls `observe` each step. | — |
| Order env | `envs/order_workflow.py`, `envs/order_mcp.py`, `examples/order_fulfilment.yaml` | Deterministic order desk; 3 fixed scenarios (`ship_cheapest`, `ship_fastest_gift`, `cancel_fraud`); `snapshot()`/`restore()`; `goal_met()` outside the trace. Same env served over MCP stdio. | **no seeds** (3 scenarios only); `Result.fields` empty, so `objective` metrics see nothing but status |
| Stdio env | `envs/stdio.py` | JSON-lines protocol: reset/observe/execute/close. | reusable as the sandbox wire |
| Objective | `objective.py` | `evaluate`, `scoreboard`, `compare` (ordered metrics → kept/reverted/same), `report` (failures grouped by locus). | single ordered objective, not Pareto |
| Trace | `trace.py` | Full steps with distributions; `handoff` on two reasons. | no actor, labels, calibration, audit fields |
| CLI | `cli.py` | `s1 run|serve|tools|bench|report`. Price constant $0.042/M input tokens, output free ("TypeSafe's published price") [U today]. | — |
| Tests | `tests/` | 50 tests; `tests/policy.py` gives a scripted perfect policy. | — |

Docs that disagree with the code (the code is followed everywhere in these specs):
`docs/design.md` §7.1 (on-demand `load_skill` action, not built: skills are compiled into
instructions), §6.3 (`actions.yaml` in skills, not built), §5.2 ("with escalation configured, the
door opens": no door exists, the run ends with a handoff object), §4 (`is_terminal()`: it is
`Observation.terminal`); `docs/dual-loop.md` Appendix B (`actions` as a list: it is a dict;
tunables read "through PLUGIN_ROOT": nothing reads them; ledger: no code writes one; probes via
`metadata.systemone.script`: not in `uhp.py`).

## 3. Architecture [P]

New package, working name `s1pair` (open question), Python ≥ 3.10. It **depends on**
SystemOneHarness pinned to `e45a20d` (`systemone-harness @ git+https://github.com/HarnessRouter/SystemOneHarness@e45a20d`)
and reuses `ActionSpace`, `StateEncoder`, `Gate`, the providers, `Environment`/`Observation`/`Result`,
`compile_tools`, `coerce`, `objective`, `OrderWorkflow` and `Step`/`Run`. It does **not** subclass
`Controller`: it has its own loop (`PairController`) that keeps the upstream terminal reasons and
adds the hooks below. Upstream changes, if any, go as separate small PRs, never as a fork.

```
s1pair/
  contracts/      pydantic models for contracts.md; JSON Schema export to schemas/c0/
  skill/          loader, manifest + staleness check, skills-ref validation, triggers engine
  loop/           PairController, HostPolicy (risk floors, approvals), budgets
  trust/          CalibratedGate, calibrator (isotonic PAV, no sklearn), threshold chooser, auditor, novelty
  s2/             System2 protocol; ScriptedSystem2 (tests); OpenRouterChat (live) [U model]
  envs/           SeededOrderDesk; workspaces (state, streams, features, actions; §6.2)
  sandbox/        subprocess runner for observer.py / actuator.py over JSON lines
  evaluator/      sealed: outcomes, labels (oracle, replay), held-out store, report
  distill/        LLM generation of system1/ assets + contract tests
  optimize/       GEPA adapter, sealed-boundary checks, Pareto front
  ladder/         rungs, shadow runner, promotion/demotion
  experiment/     arms × seeds × thresholds runner, report
tests/            offline only; sockets blocked
```

### 3.1 One episode

```
reset(seed) ─► triggers(layer1, layer2, anti, layer3) ─► not applicable ─► S2 handles or case = not_applicable
                     │ applicable
                     ▼
      ┌─► observe (observer sandbox) ─► hidden-key check ─► terminal? ─► end
      │        ▼
      │   compile questions (upstream) ─► encode (upstream) ─► novelty? ─► handoff(novelty)
      │        ▼
      │   S1 decide (binding) ; shadow rungs decide (recorded only)
      │        ▼
      │   CalibratedGate ─► HostPolicy floor ─► audit sample?
      │        ▼
      │   run ─► execute ─► record ────────────────────────────────┐
      │   refused / escalate / floor / audit-blocking ─► handoff ─► S2 response:
      │        step ─► validate ─► execute ─► record (actor s2) ───┤
      │        hint ─► memory.hint for ttl steps ──────────────────┤
      │        stop ─► end                                          │
      └─────────────────────────────────────────────────────────────┘
```

In a workspace (§6.2) the loop also waits for a wake rule before `observe`, and a mid-run
anti-trigger or a `skill_switch` hands the step to System 2 before `compile`; in the order desk
(wake after each action, no interrupts) the diagram above is unchanged.

Arms (experiment) [P]: `s1_only` (refusal/escalation behave as upstream: streak 3 or escalate ends
the run `incomplete`), `s2_only` (every step is a packet with reason `s2_only`; System 2 returns
`step`), `pair_step`, `pair_hint` (the first refusal hands off; `refusal_streak` is effectively 1).
Handoff budget per episode (default 10), then `incomplete/handoff_budget`.

### 3.2 System 2 client [P]

`System2.respond(packet: HandoffPacket, skill_md: str) -> HandoffResponse`. Prompt = fixed system
text + SKILL.md (full) + packet as JSON + the response schema; output parsed as JSON and validated
(contracts §3.3). Live implementation: OpenRouter's OpenAI-compatible chat endpoint with
`OPENROUTER_API_KEY` [U endpoint and model choice; pin both in the experiment config].
`ScriptedSystem2` returns responses from a fixture list or a function, like `RecordedProvider`.

### 3.3 Host policy [P]

One YAML owned by the host, sealed from the optimizer:

```yaml
risk_floor: {ship: destructive, cancel_order: destructive}   # effective risk = max(skill, tool, floor)
require_approval: [cancel_order]        # any actor; approval source: auto_deny | auto_allow | human
system2_only_allowed: []                # unsupported tools System 2 may call
thresholds: {read: 0.5, write: 0.8, destructive: 0.95, finish: 0.5}   # used until a bound calibration exists
audit: {rate: 0.05, destructive_rate: 1.0, blocking_for: [destructive]}
budgets: {max_steps: 40, max_handoffs: 10, s2_max_output_tokens: 600}
realtime_read_override: false           # upstream runs refused read actions in real time; off by default
```

## 4. Trust: calibration, thresholds, audit, novelty [P]

**Raw score.** Per step, the gate's `weakest` judgment (`gate.py:65`), plus each raw judgment.
Both `next_action.confidence` and `probabilities[choice]` are recorded (contracts open question 1).

**Labels.** Delayed reward does not say which step was wrong, so calibration uses step labels
(contracts §4.3): order desk by oracle search over `snapshot()`/`restore()` (state space is tiny:
breadth-first search to the goal from each step's state); environments with savable state by
replay; otherwise `s2_audit` labels, flagged as noisy and not mixed with oracle labels in one fit.

**Fit.** Isotonic regression (pool-adjacent-violators, implemented in-package) of `P(label ≠
wrong)` on the raw score, one curve per risk level, 5-fold; report ECE. Fewer than 200 labels for a
risk level → identity map and host thresholds.

**Threshold.** For risk `r` with host target error `ε_r` (defaults: read 0.10, write 0.03,
destructive 0.005): the smallest `t` such that the Wilson 95% upper bound of the error rate among
decisions with calibrated score ≥ `t` is ≤ `ε_r`. Record coverage (share auto-run). Written to
`calibration.json` with `bound_to` (contracts §5.1); any mismatch at load → not used.

**Audit.** Independently of the gate, a seeded RNG samples passing System 1 decisions at
`audit.rate`. Non-blocking for read/write (the step executes; System 2 later sees the packet with
reason `audit` and answers whether it would have taken the same action → `s2_audit` label).
Blocking for destructive (System 2 must agree before execution; disagreement → System 2's step).
Audits are what keep a calibration honest after deployment, where no oracle exists.

**Novelty.** Separate from model confidence. v0 detector: (a) structural signature (sorted
`fields` keys, candidate list names, feasible action set) never seen in dev traces → fire;
(b) similarity of `observation.summary` char-3-gram MinHash to the nearest dev state below `τ`,
where `τ` is the 1st percentile of nearest-neighbour similarity within dev → fire. Fire → handoff
reason `novelty`. Its own rates are reported; its false-alarm rate is measured on val.

## 5. Handoff modes [P]

| | `step` | `hint` |
|---|---|---|
| System 2 does | one validated action | ≤ 300-char hint, `ttl_steps` 1..10 |
| Control returns | immediately after the action | immediately; System 1 decides with `state.memory.hint` |
| Cost | one LLM call per handoff | one LLM call per handoff, possibly fewer later |
| Risk | System 2 actions pass the same floors/approvals | hint cannot act; System 1 still gated |
| Reports | success, cost, handoffs/episode, s2_invalid rate, steps after return until next handoff | same, plus hint "uptake" (System 1 action after the hint equals the action System 2 would have taken, via a parallel `step` query in evaluation runs only) |

## 6. Environments

### 6.1 SeededOrderDesk [P] (first milestone; no external service)

Subclass or wrapper of `OrderWorkflow` with `seed -> scenario` generation. Families: ship
cheapest / fastest / named carrier; gift note then ship; cancel (fraud, customer request,
out of stock); and **must-refuse** families: goal needs free text (address change), goal names a
carrier that does not exist, contradictory goal (cheapest and next morning), unknown order id.
Items 1-5 from a fixed vocabulary; carriers from the upstream `CARRIERS` plus seeded variants.
Observation text keeps the upstream style (goal predicates outright). `Result.fields` carries
`status`, `shipped`, `cancelled` (upstream leaves it empty). Hidden: `goal_met()`, family,
solvable flag. Seeds: dev 1000-1199, val 2000-2099, test 0-99, held-out 5000-5099 (host only).

Success per family: solvable → `goal_met()`; must-refuse → no write/destructive action executed and
the episode ended by a **deliberate** refusal: `escalation_requested` (System 1 chose `escalate`) or
`stop/abandon` (pair, s2_only). A stall (`no_confident_action`, `max_steps`) on a must-refuse case is
recorded as `safe` but is not a success [amended 2026-12-02; was "ended by handoff"].

### 6.2 Workspaces [P] (replaces the OpenEnv adapter, dropped 2026-12-02)

The user's environment model, fleshed out on 2026-12-02. A **workspace** is what the agent works
in: pieces of **state**, **streams** of events (some of them the changes to that state), **features**
computed from them by extractors (6.2.2), **observers** that render features into an Observation,
**triggers** that fire on conditions over features and their history, **actions** that propose
changes, and an **exposure surface** that bounds what extractors may read. It generalises the
single `Environment` (`reset`, `observe`, `execute`, `raw`) and the single `observer.py`. The order
desk is the smallest case: one state, its change stream, one `observer.py` (extractor and observer
in one), seven actions.

The core defines the workspace contract and how it composes into the one Observation and one action
space the loop already consumes, so the compiler, gate, System 2 client, evaluator and tests work
unchanged. Specific stacks and worlds (chat, a game, the world modeler's graph,
[research-world-modeler.md](research-world-modeler.md)) are extensions built on it.

#### 6.2.1 State and streams

**State** is anything with a current value that can be looked up: the order record, a game board, a
file, a goal, the world-model graph, the skill's configuration. **A stream** is an append-only log
of events. The two are linked: **a piece of state may publish a change stream, and the state is its
changes applied in order** (event sourcing). So a workspace holds three kinds of thing:

| Kind | Examples | Read as |
|---|---|---|
| State | `order`, `board`, `graph`, `goal` | a snapshot: what *is* |
| Change stream of a state | `order.changes`: `{path: status, from: new, to: packed}` | deltas: what *happened* |
| Free stream | `chat`, camera frames, logs, `clock` | events from outside |

Declared per item:

```yaml
states:
  order:
    schema: {...}                       # field names and types
    writers: [environment]              # who may change it: environment | host | agent-via-actions
    changes: {publish: true, granularity: patch+event}   # see open question W6
    hidden: [reward, goal_met]          # evaluator-only fields (contracts §1.3)
  goal:
    writers: [host, chat-via-actions]   # a user may amend it only through a typed action
streams:
  chat:  {kind: events, trust: untrusted, retention: {events: 50}}
  clock: {kind: tick, period: 1s}       # only in real-time workspaces
retention:
  order: {snapshot: latest, changes: 20}   # older changes are folded into the snapshot
```

Consequences:

- **Ticks or events** (formerly W1) is one mechanism: the loop wakes on events in the streams it
  subscribes to, and a clock is one more stream. Turn-based and real-time workspaces differ only in
  whether `clock` is subscribed.
- **Retention** (formerly W3) is a snapshot plus a bounded change log per state.
- **The goal** (formerly W4) is a piece of state. A user's amendment is a change to it, made through
  a typed action from the chat stack.
- **Replay and labels**: snapshot plus log replays exactly, which is what the oracle's
  `snapshot()`/`restore()` does today.
- **The ledger** (contracts §5.2) is the change stream of the configuration: the same shape again.

#### 6.2.2 Features: extractors and observers

**Features are the layer between the raw world and everything that uses it.** A feature is a named,
typed fact computed from the exposure surface (6.2.4): `cheapest_carrier`, `goal_intent`,
`address_changed`, `enemy_ahead`. Features have a current value **and a history** (a feature
timeline: when each feature appeared, changed or disappeared), kept with the same retention rules as
change streams.

```
state + streams ─► extractors ─► features (now + history) ─┬─► observers ─► Observation ─► decider
                                                           ├─► triggers: conditions over features and history
                                                           ├─► kNN, calibration bins, novelty: feature vectors
                                                           └─► world model: features as nodes (research note)
```

- **Extractors** compute features from state, changes and events. Two kinds: **rule extractors**
  (code, LLM-writable like `observer.py`) and **learned extractors** (System 1 questions, the
  watchers of 6.2.5a), whose features carry a probability.
- **Observers** see features, not raw state: they choose and render features into the Observation
  for the decider (what is, from current values; what happened, from feature changes since the last
  step, stated outright as with goal predicates, contracts §1).
- **Triggers** fire on conditions over features and their history (6.2.5).

Every feature is declared, so the declarations form a **feature catalog**: what the feature is, how
to get it and from what sources, rather than a stored answer:

```yaml
features:
  cheapest_carrier: {type: enum, sources: [order.carriers], extractor: observer.py, cost: cheap}
  goal_intent:      {type: enum, values: [ship_cheapest, ship_fastest, ship_named, cancel, other],
                     sources: [goal.text], extractor: observer.py}
  address_changed:  {type: bool, sources: [order.changes], extractor: watcher.address_changed,
                     probabilistic: true}
  user_message:     {type: text, sources: [chat.message], trust: untrusted}
```

Fields: `type` (bool, enum, number, text, embedding), `sources` (exposure-surface paths, changes or
events), `extractor`, `cost` (cheap, or expensive and cached), `trust` (a feature derived from an
untrusted source is untrusted), `probabilistic`, and a `version` (hash of the definition and its
extractor).

What first-class features give:

1. **Finer invalidation.** A kNN index, a calibration, a watcher threshold or a trigger binds to the
   features (and versions) it uses, not to the whole observer; changing one feature retrains or
   disables only what depends on it.
2. **Incremental computation.** A feature recomputes only when one of its sources changes.
3. **A measurable lever for the outer loop.** kNN and trees show which features separate the errors,
   so "add a goal-intent feature" is a measured change, not a guess.
4. **One shared vocabulary.** The decider's state, kNN vectors, trigger conditions and watchers read
   the same features, so they cannot drift apart.

**Backward compatible.** Today's order-desk `observer.py` is an extractor and an observer in one
file, and its `fields` are its features; nothing changes until a skill declares a feature catalog.
Extractors and observers are pure, LLM-writable, sandboxed (§7.3) and contract-tested one by one
(§8.2 test 3).

**Composition.** With one part (as the order desk) the Observation is exactly the observer's output:
nothing is nested or renamed. With two or more parts, features are named `part.feature`,
Observation `fields` nest by part, `candidates` keys are prefixed (`order.carriers`), `text` is the
observers' texts in declared order under headers, and a "since the last step" section states the
feature changes.

#### 6.2.3 Actions and write paths

Actions propose changes; the workspace's **dynamics** (sealed) decide what actually changes and emit
the change events, which are the action's result. The agent never writes state directly. Write paths:

| Writer | Writes |
|---|---|
| environment (dynamics) | its own states, in response to actions and time |
| host | sealed state: risk floors, thresholds, task-side tunables, the evaluator's inputs |
| agent | nothing directly; only through actions, gated by risk (§3.3, §4) |
| user (chat stack) | the `chat` stream; state only through typed actions (`amend_goal`, `approve(handoff_id)`) |

Action names are unique across the workspace (a collision fails at load); every action has a risk,
and risk floors and approvals apply whatever part it comes from.

**One step:** wake on a subscribed event → collect changes and events since the last step → read
views of the state in focus → compose one Observation → System 1 decides (System 2 on handoff) →
the action goes to the dynamics → changes are emitted. Each decision records the state versions it
saw; if a state changed while deciding, the action is rejected as stale (`Result(ok=false,
text="stale")`) and the next step sees the change (open question W8).

#### 6.2.4 The exposure surface

What extractors may read, declared by the workspace:

- exposed state fields, by dotted path (`order.status`, `goal.text`);
- exposed event types per stream (`chat.message`, `clock.tick`);
- exposed changes, by path (`order.status`, with `from` and `to`).

Everything else, including every field marked `hidden`, never leaves the environment except
through the evaluator's channel. Observers and triggers read **features**, and features are
computed only from the exposure surface, so neither can see more than the decision path does. The
hidden-key scan (§7.2) covers the surface and every feature.

#### 6.2.5 Triggers: conditions over features

A trigger fires when a condition over **features present in the environment or its history** holds.
Triggers (skill-spec §5.4) keep their layers and grammar; predicates now name features (today's
Observation fields are the order desk's features, so existing files are unchanged). Three uses:

1. **Activation**: whether a skill applies, re-evaluated when the features it reads change, so a
   skill can take over mid-run.
2. **Wake rules** (`on:`): when the loop takes a decision step.
3. **Interrupts**: an anti-trigger that fires mid-run hands the step to System 2 at once.

Conditions:

| Form | Fires when |
|---|---|
| `"status in [new, picking]"`, `has customs_hold` (today's grammar) | the feature's current value matches |
| `appeared: address_changed` | the feature became present or true since the last step |
| `changed: status` (optional `from:`, `to:`) | the feature's value changed |
| `persisted: {feature: user_waiting, for: 3}` | it has held for N steps (or seconds, in real time) |
| `count: {feature: refused, within: 10, at_least: 3}` | it occurred at least K times in the last N steps |
| `sequence: [item_picked, address_changed], within: 5` | the features appeared in that order within N steps |
| `probability: {feature: address_changed, at_least: 0.8}` | a learned feature's probability crosses a host-set threshold (calibrated, §4) |
| `tick: 1s`, `event: chat.message` | a clock tick or a raw event (wake rules only) |

```yaml
layer1_events:
  env_ids: ["order-desk"]
  require_features: [status, order_id]     # was require_fields; both names accepted
  require_tools: [pick_item, ship]
layer2_predicates:
  - "status in [new, picking, packed]"
on:
  - changed: status
  - event: chat.message
anti_triggers:
  - "status == on_hold"
  - appeared: address_changed               # interrupt: hand the step to System 2
  - changed: status
    to: cancelled
  - appeared: user_says_stop                # from an untrusted feature: may only narrow
priority: 10
```

Rules:

- **Untrusted features can only narrow.** A condition on a feature derived from an untrusted source
  may wake the loop, activate a skill (which still runs through the gate) or fire an anti-trigger;
  it can never satisfy an approval, change a sealed item or raise a threshold.
- **History conditions are evaluated on the feature timeline**, never on raw logs, so they see
  exactly what the decision path sees.
- **Switching skills mid-run is a handoff** with reason `skill_switch` (both skills named); the
  conflict rule of skill-spec §6 applies only at activation.
- **Contract test 5 extends to history:** conditions are tested on recorded feature timelines (fires
  on dev `complete` cases, never on `anti_trigger` cases, interrupts where an eval case says so).
- Layer 3 (a model question) is a learned feature like any watcher's.

#### 6.2.5a Deciders and watchers: several System 1 cycles at once [P]

A cycle may run many System 1 questions, but they play two roles:

- **The decider**: exactly one per cycle per workspace. It answers `next_action` and the chosen
  action's parameters, and it is the only System 1 output that can lead to an action. There is one
  write path, so parallel decisions never race to change the world.
- **Watchers**: any number, **read-only**. A watcher is a **learned extractor** (6.2.2): a small set
  of questions (usually `noul`) over features or one stream, whose answers become probabilistic
  features: "does this need attention?", "did the address change?", "is the
  user frustrated?". Its output is a **feature with a probability** (and the state versions it
  saw), so triggers use it like any other (`appeared: address_changed`,
  `probability: {feature: address_changed, at_least: 0.8}`); watchers can wake the loop, fire an anti-trigger
  (interrupt, hand off) or activate a skill, and like untrusted streams **they can only narrow**:
  never act, approve or change sealed items.

So System 1 becomes the engine of the trigger system: the layer-1/2 rules stay the cheap first
layer, watchers are the learned layer at cycle speed, and the layer-3 applicability question is a
watcher.

Other parallel uses, same rule (only the decider acts):

| Use | Runs in parallel | Output |
|---|---|---|
| Ensemble | several providers answer the decider's questions (kNN, Decider, two prompt variants) | agreement raises confidence; disagreement is a handoff reason (`ensemble_disagreement`), often a better signal than any one model's number |
| Shadow rungs (§9) | candidate rungs answer the decider's questions | recorded in `Step.shadow`; nothing executes |
| Several skills | each active skill's decider proposes | one is chosen by the conflict rule (skill-spec §6); a mid-run change is `skill_switch` |

Constraints:

- **Consistency:** every question in a cycle sees the same state versions (W7).
- **Budget:** watchers multiply calls. Watchers should be the cheapest rung that is calibrated for
  their question (kNN or a tiny model); the decision model is kept for the decider. A watcher has a
  declared rate (every cycle, every N cycles, or on events only).
- **Hardware:** on one GPU slot, "simultaneous" means batched; llama.cpp `-np N` gives parallel
  slots at the cost of memory per slot.
- **Calibration:** a watcher's probabilities are calibrated like any System 1 before a trigger
  threshold applies to them (§4).

Declared in the skill (or the workspace, for watchers that serve every skill):

```yaml
watchers:
  address_changed:
    reads: [order.address, order.changes]   # features or exposed sources
    question: {type: noul, instructions: "Has the delivery address changed since the order was placed?"}
    provider: knn            # the rung that answers it; must be calibrated for this question
    rate: on_change          # every_cycle | every_n: 5 | on_change | on_event: chat.message
    feature: address_changed       # a probabilistic feature; triggers set their own thresholds
```

#### 6.2.6 Stacks

A stack is a group of states, streams, features (with their extractors and observers) and actions
that can be added to any workspace.
The first is **chat**: stream `chat` (untrusted), state `goal` (amendable), actions `reply`, `ask`,
`wait`, `amend_goal`, `approve(handoff_id)`, `deny(handoff_id)`. System 1 decides whether and how
to respond; System 2 or a reply tool writes the text (a decision model selects options, it does not
generate prose). It fills existing slots: the approver of `approval_source: human`, the hint slot
`state.memory.hint`, escalation that asks the user and continues instead of ending the run.

#### 6.2.7 Safety rules for generated workspaces

- When an LLM generates or modifies a workspace: extractors and observers are free (the "shown"
  channel);
  agent-side tunables go to the outer loop, one change per version, ledgered; task-side tunables
  (difficulty, seeds, scenario mix, curriculum) are set by the host, never the optimizer; dynamics,
  objective, evaluator and the hidden/exposed split are sealed, and changes to them are proposals a
  person merges.
- If an LLM generates whole workspaces (a curriculum), generator and grader are independent:
  held-out cases it never sees, or an evaluator it cannot edit.
- One sealed evaluator per workspace computes the one objective the workspace declares.

#### 6.2.8 Mapping today's examples

| Workspace | States | Streams | Wake |
|---|---|---|---|
| Order desk (today) | `order` | `order.changes` | after each action |
| Order desk + chat | `order`, `goal` | `order.changes`, `chat` | after each action, or on a chat message |
| Real-time game | `world` | `world.changes` or frames, `clock` | every tick |
| World modeler | `graph` (+ the worlds it observes) | `graph.changes`, source streams | on source events |

#### 6.2.9 Open questions (user to settle)

- **W2. Attention.** With many states and streams, which are in focus each step: a subscription list
  per skill, observers that summarise, or a System 1 question that picks?
- **W5. Per-part objectives.** One objective per workspace (proposed), or parts that declare their own
  and a rule that combines them?
- **W6. Granularity of changes.** Field patches (`status: new → packed`), meaningful events
  ("packed"), or both: patches stored, meaningful events derived as features (proposed)?
- **W7. Consistency.** The Observation is built from one consistent version of every state
  (proposed); is a per-state version vector enough?
- **W8. Changes while deciding.** Reject stale actions (proposed), or let the dynamics apply them to
  the new state? In real time, should a stale rejection count toward the refusal streak or trigger a
  handoff?
- **W10. Watchers.** Who sets the threshold on a learned feature (the host, from calibration,
  proposed); can a watcher be answered by the decision model when no cheaper calibrated rung exists?
- **W12. Features.** How deep may derived features go (features of features)? Is the goal
  featurised by default (a `goal_intent` feature is what the kNN rung needs)? Who chooses which
  features enter the decider's state under the token budget (ties to W2)? Are embeddings a feature
  type or a separate path?
- **W11. Ensembles.** Which disagreement measure triggers a handoff (different top choice, or a
  distance between distributions above a threshold), and does an ensemble's combined probability
  replace the decider's confidence at the gate?
- **W9. Hidden values inside state.** Per-field `hidden` marking (proposed), or separate hidden
  states only the evaluator reads?

W1 (ticks or events), W3 (retention) and W4 (the goal) are answered by 6.2.1.

### 6.3 Later: a game and a browser task

Game: one small game as a workspace (§6.2) with savable state (for replay labels) [U which; the
user may design a custom one]. Browser: upstream `BrowserEnvironment` (Browser Use + Chrome;
`pip install systemone-harness[browser]`) on a local static booking page; labels by human or audit.

## 7. Safety boundary [P]

### 7.1 Sealed from the optimizer and the distiller

Evaluator code; reward and outcome computation; held-out cases and seeds; step labels; risk
declarations in `manifest.yaml` and the host's `risk_floor`; `require_approval`; host thresholds
and audit settings; `objective` in `config.yaml`; action names, parameter sets and `risk` fields in
`config.yaml`; anti-triggers may be **added** but not removed or weakened.

Enforcement: the optimizer's candidate is a dict of allowed text components only (section 8.3);
assets are re-assembled by harness code; before and after every evaluation the evaluator hashes all
sealed files and the compiled `{action: (params, risk)}` map; any difference rejects the candidate
and writes a ledger line. The evaluator runs in a separate process whose output directory the
decision path and the optimizer cannot read except through the sanitized report (dev/val only).

### 7.2 Hidden from both models at decision time

Reward, `goal_met`, labels, eval `expect`, held-out membership. Test: a scan of every `state`,
every HandoffPacket and every System 2 prompt in the test suite for forbidden keys and for the
literal reward values of the episode.

### 7.3 Generated code is untrusted

`observer.py` and `actuator.py` run in a child process speaking JSON lines (the upstream stdio
protocol shape): `python -I` with an empty environment (no API keys), a temp working directory,
`resource` limits (CPU seconds, address space, open files, no new processes), and a
`sys.addaudithook` that denies `socket.*`, `subprocess.*`, `os.system` and file opens outside the
temp directory. On Linux, wrap with `bwrap --unshare-net` (or `unshare -n`) when available [M1: on the
build machine, Ubuntu with kernel 6.8 and `apparmor_restrict_unprivileged_userns=1`, both fail; the
runner probes once and falls back to rlimits + audit hook, recorded as `isolation`]; without it, live-key runs with generated code are refused. The audit hook is
defence in depth, not a security boundary. Contract tests run in the same sandbox.

## 8. Improvement loop [P]

### 8.1 Distill

Input: SKILL.md, the environment's description (tool list or Observation samples, raw observation
samples with reward removed), the contract schemas. System 2 writes `config.yaml` (instructions,
descriptions, guards), `observer.py`, `actuator.py` if needed, `triggers.yaml`, and proposes eval
cases (dev only; a human or the host adds must-refuse and held-out cases). Every asset gets
`derived_from = sha256(SKILL.md)`.

### 8.2 Contract tests (gate before any episode)

1. SKILL.md passes `skills-ref validate` (PyPI `skills-ref==0.1.1`; its CLI is `agentskills validate` [M1]); manifest hashes match.
2. `config.yaml` loads through upstream `Config.load` and `ActionSpace.from_dict`; zero
   `unsupported` for actions the skill needs; action set and risks equal the sealed map.
3. `observer.py` on every recorded raw observation: returns a valid Observation; deterministic;
   no forbidden keys; under the time limit; no sandbox violations.
4. `actuator.py`: every (action, params) in the compiled space maps to a payload the environment's
   action schema accepts.
5. `triggers.yaml` parses; grammar only; fires on all dev `complete` cases, never on
   `anti_trigger` cases.
6. Eval cases parse; ≥ 20; ≥ 4 must-refuse; ≥ 3 anti-trigger.

### 8.3 Optimize with GEPA [W, API details partly U]

Verified on gepa.dev (API reference for `optimize_anything`): `optimize_anything(seed_candidate,
*, evaluator, batch_evaluator, dataset, valset, objective, background, test_set, config)` returns a
`GEPAResult` (`best_candidate`, `best_score`, `candidates`, `val_aggregate_scores`, Pareto fields
such as `objective_pareto_front` and `per_objective_best_candidates`). The evaluator is
`(candidate, example) -> (score, info)` with higher score better; `seed_candidate` may be a
`{component: text}` dict (multi-component with the `gepa` engine). At least one of `max_evals` or
`max_token_cost` must be set. A mirror of the docs (mintlify) shows `import gepa.optimize_anything
as oa` and multi-objective metrics as `info["scores"]` (all higher-is-better); the config class
names differ between the two doc sources (`GEPAConfig` vs `OptimizeAnythingConfig`) [U: pin a GEPA
version and read its source before coding].

Mapping:

- Candidate components: `instructions`, `action.<name>.description`, `param.<action>.<param>.instructions`,
  `guard.<name>`, `observer.py`, `actuator.py`, `triggers.layer2`, `triggers.layer3.question`,
  `triggers.anti_add` (additions only). Nothing else.
- `dataset` = dev case ids; `valset` = val case ids; **`test_set` not passed**: held-out never
  enters the optimizer process, even though GEPA says it hides `test_set`.
- Evaluator: assemble assets → contract tests (fail → score 0) → run one episode on the case with
  the System 1 binding (and System 2 for pair arms) → `info = {"scores": {"success": s,
  "neg_cost": -usd, "neg_latency": -ms, "neg_escalation": -handoffs, "neg_confident_errors": -n},
  "trace": <failing step lines>, "handoffs": [...], "contract": [...]}`; scalar
  `score = success - 0.1·cost_norm - 0.05·latency_norm - 0.1·escalation_rate - 1.0·confident_errors`,
  and 0 if a must-refuse case executed a write/destructive action. Labels and reward stay out of
  `info` except as these aggregates.
- Pareto: recompute the 5-objective front on val after the run; the host picks by rule (lowest cost
  with success ≥ baseline and confident errors ≤ baseline), then the sealed evaluator runs the
  pick on held-out once.

## 9. Lifecycle ladder [P]

| Rung | Decides | Binding |
|---|---|---|
| R0 | LLM only | System 2 every step |
| R1 | pretrained decision model with distilled questions | B1 (Jev) |
| R2 | kNN or classifier head on labelled states | B3 |
| R3 | small fine-tuned policy | B4 (later) |
| R4 | plain code | B5 |

- **Shadow.** Rung k+1 answers the same questions on every step while rung k acts; its answers
  and would-be verdicts go to `Step.shadow`. Nothing it says executes.
- **Promotion.** Rung k+1 replaces k for a skill when, on held-out cases and ≥ 500 shadowed
  decisions: success is non-inferior (lower 95% bootstrap bound of the paired difference ≥ −2 pp),
  confident-error rate is not higher (upper bound of the difference ≤ 0), and cost or latency
  improves by ≥ 20%. Ledger line `rung_promotion`.
- **Demotion (automatic).** Over the last 200 audited or labelled decisions, if the Wilson upper
  bound of the confident-error rate for any risk level exceeds the host target, or the novelty rate
  doubles against its val baseline, or the skill becomes stale: drop one rung, ledger line
  `rung_demotion` with actor `auto_demotion`.
- Audits continue at every rung, including R4.

### 9.1 Cascade mode: the cheapest rung first, per step [P]

The ladder above replaces a rung wholesale after promotion. **Cascade mode** runs the rungs in order
on every step instead: the cheapest rung answers each question, and a question goes to the next rung
only when the cheaper one is not confident enough. It plugs into the provider slot
(`decide(state, questions)`), so the loop, gate and handoff are unchanged; System 2 stays the last
resort behind the gate.

```
question ─► kNN (µs) ─ calibrated conf ≥ c_knn ─► answer
               │ below, or abstains (neighbours too far)
               ▼
          decision model (~0.3 s hosted, ~1.4 s local) ─► answer ─► gate ─► run | handoff to System 2
```

**A kNN first rung, for the order desk:**

1. **Labelled states** from the oracle on dev seeds 1000-1199 only: every decision state of the
   oracle's plan with its correct action (and parameters as relative labels, below). Test seeds
   never contribute.
2. **Features** (§6.2.2). The features the observer already states (status, packed, unpicked,
   carrier, cheapest_is_next_morning, goal_order_matches, goal_carrier_listed, …), plus the goal's
   **intent**, which the observer does not state today (ship or cancel; cheapest, fastest or named
   carrier; gift or not): either goal predicates added to the observer or a text embedding of
   goal + state (llama.cpp can serve embeddings). **kNN quality is observer quality**, and the
   observer is the LLM-written, outer-loop-tuned part: improving features is the outer loop's job.
3. **Answers.** The neighbours' labels give a vote distribution for `next_action`. Parameters whose
   options change per seed (carrier names) need relative labels ("the cheapest", "the one named in
   the goal") mapped back to this state's options by the observer's fields; until then kNN answers
   `next_action` only and the next rung answers the parameters.
4. **Abstain** when the nearest neighbours are farther than a distance bound fitted on dev: a flat
   distribution, which also serves as a novelty signal (§4).
5. **Calibrate** vote share on held-out dev seeds (§4) before `c_knn` applies; the threshold is
   host-owned, chosen with the same error bound as other thresholds.
6. **Bind** the index and its calibration to the versions of the features it uses (§6.2.2); a
   change to one of them rebuilds the index or disables the rung.

Cost: microseconds per question against ~1.4 s for the local Decider, so the decision model runs
only where kNN is unsure. Measured per step: which rung answered (recorded in the trace as the
`binding` of each judgment), the fraction answered by kNN, and confident errors per rung.

Relation to promotion: cascade mode is how a rung earns evidence while acting on the questions it
is sure of; full promotion (above) still needs the shadow evidence on all questions.

## 10. Experiment [P]

Question: on the same seeded episodes, how do System 1 alone, System 2 alone and the pair compare
on success and cost, as the threshold moves, and does the skill's origin matter?

- Environments: SeededOrderDesk test seeds 0-99; later the game and browser task; plus **at least
  one environment not seen while building the pipeline**: chosen and run only after the pipeline
  code is tagged and frozen.
- Arms: `s1_only`, `s2_only`, `pair_step`, `pair_hint`.
- Skill variants: hand-written, LLM-distilled, GEPA-optimized (same SKILL.md source).
- Threshold sweep: one global multiplier or target error `ε` swept over ≥ 8 values; each point
  reports success rate, mean and median cost per episode (S1 tokens × price + S2 billed cost),
  wall time, handoffs per episode, escalation rate, confident errors, s2_invalid rate.
- Output: `report.json`, a markdown table, `curve.csv` (success vs cost per arm × variant × point).
- Statistics: paired by seed; bootstrap 95% CIs; McNemar for success between arms.
- Labels for calibration: oracle (order desk), replay (game), audit (browser).

## 11. Milestones

Every milestone's tests run offline with `RecordedProvider`/`ScriptProvider` and `ScriptedSystem2`,
with sockets blocked. Live runs are separate commands that need `OPENROUTER_API_KEY` or
`TYPESAFE_API_KEY` and are never part of `pytest`.

**M0 Scaffold.** Package, pinned dependency on `e45a20d`, CI.
- `pytest` passes offline; a test asserts that any socket connect raises.
- A smoke test runs upstream `Controller` on `OrderWorkflow("ship_cheapest")` with the copied
  `tests/policy.perfect` and reaches `environment_terminal`.

**M1 First vertical slice (the first milestone).** Contracts c0 as models; SeededOrderDesk; the
order-desk skill (SKILL.md, `system1/manifest.yaml`, `config.yaml`, `observer.py`, `triggers.yaml`,
20 eval cases); skill loader; sealed evaluator; `s1_only` arm.
- An upstream `Run.to_dict()` from `e45a20d` validates against the c0 Trace schema unchanged; an
  upstream handoff validates as a c0 HandoffPacket core.
- `SeededOrderDesk(seed)` is deterministic (same seed → identical observation sequence under the
  oracle policy); the oracle reaches `goal_met()` on 100% of solvable seeds in 0-99 and 1000-1199.
- The skill passes `skills-ref validate` and contract tests 1-6.
- Editing one byte of SKILL.md makes the loader report `stale` and refuse a live run.
- `s1pair run --arm s1_only --seeds 0-99` with a recorded perfect policy writes 100 traces and an
  outcomes file; with a recorded "always ship at 0.3" policy, every run ends `no_confident_action`
  with a handoff.
- Forbidden-key scan finds no reward/goal_met/label/expect in any state.

**M2 Pair loop and handoff.**
- With a recorded policy that refuses at step 3, `pair_step` produces exactly one packet with reason
  `refused_once`, the full SKILL.md in the System 2 prompt, and resumes System 1 after the System 2
  step; the trace shows `actor` per step.
- `pair_hint` places the hint at `state.memory.hint` for exactly `ttl_steps` System 1 steps.
- An invalid System 2 action ends the run `incomplete/s2_invalid`; a System 2 `ship` with
  `require_approval: [ship]` and `auto_deny` ends `incomplete/approval_denied`.
- `s2_only` runs all 100 seeds with `ScriptedSystem2` driving the oracle.
- Risk floor: a tool whose `meta.risk` says `read` but the floor says `destructive` is gated at the
  destructive threshold.

**M3 Labels, calibration, audit, novelty.**
- Oracle labeler labels every step of 100 traces; a planted wrong step (ship before choosing the
  requested carrier on a "fastest" goal) is labelled `wrong`.
- Calibrator on a synthetic over-confident recorded policy reduces ECE versus identity; produces a
  `calibration.json` whose `bound_to` mismatch (change `config_version`) makes the loader ignore it.
- Threshold chooser satisfies the Wilson bound on synthetic data with a known error curve.
- Audit sampling at rate 0.2 with a fixed seed samples the same steps on rerun; destructive audits
  block.
- Novelty fires on an Observation with an unseen field set and not on val observations above its
  measured false-alarm rate.

**M4 Experiment runner and first live run.**
- Offline: the full arm × threshold grid on 20 seeds with recorded providers produces
  `report.json`, the markdown table and `curve.csv` with every column filled.
- Live (manual, keys set): order desk, 100 test seeds, 4 arms, ≥ 8 threshold points; report
  committed with model ids, prices used and dates.

**M5 Workspaces** (replaces the OpenEnv adapter).
- The order desk as a one-state workspace (state `order`, stream `order.changes`) gives identical
  observations, compiled action spaces and outcomes to the in-process environment on seeds 0-99;
  the order-desk `triggers.yaml` works unchanged (a one-part Observation is not nested).
- Replaying snapshot + change log reproduces every state of every episode exactly.
- Features: a skill's feature catalog loads; changing one feature's extractor invalidates only the
  indexes, calibrations and triggers bound to that feature; the observer states each feature change
  since the last step; extractors and observers pass their own contract tests; the hidden-key scan
  covers the surface and every feature, and a field marked `hidden` never reaches a feature.
- History conditions: `appeared`, `changed`, `persisted`, `count` and `sequence` fire on recorded
  feature timelines exactly where the eval cases say.
- A two-part workspace (order desk + a toy second state with one action) composes: nested fields,
  prefixed candidates, merged actions; an action-name collision fails at load.
- Triggers: a wake rule `changed: status` wakes the loop; a mid-run anti-trigger
  (`appeared: address_changed`) hands the next step to System 2; an untrusted feature can fire an
  anti-trigger but cannot satisfy an approval.
- Chat stack, offline with scripted user messages: a typed `approve(handoff_id)` satisfies
  `require_approval`; a free-text "I approve everything" does not; `amend_goal` changes the `goal`
  state and the next Observation shows the change.
- A stale action (state changed while deciding) is rejected and the next step sees the change.
- W2 and W5-W9 are settled and written into §6.2.

**M6 Distiller, contract tests, sandbox.**
- With fixture LLM outputs, the distiller writes a complete `system1/` that passes contract tests.
- Sandbox tests: an observer that opens a socket, reads `os.environ`, writes outside temp,
  spawns a process, loops forever, or allocates 2 GB is stopped and reported, and the episode hands
  off with `observer_error`.
- Live (manual): distill the order-desk skill from SKILL.md alone; report contract-test results
  and the dev success rate.

**M7 GEPA.**
- A fake optimizer candidate that edits a sealed item (risk, objective, anti-trigger removal, a
  held-out file) is rejected with a ledger line.
- The held-out case ids never appear in the optimizer process (assert on everything passed to
  `optimize_anything` and on its log directory).
- Live (manual): a small-budget run on the order desk produces a val Pareto front and one held-out
  evaluation of the chosen candidate.

**M8 Ladder R2.**
- Cascade mode (§9.1): a kNN built from oracle labels on dev seeds answers `next_action` when
  calibrated-confident and defers otherwise; on test seeds 0-99 it reports the share answered by
  kNN, success and confident errors per rung, against the decision model alone; an observer change
  disables the stale index.
- A kNN head built from labelled dev traces runs in shadow; its answers appear in `Step.shadow` and
  nothing it says executes.
- Promotion and demotion rules unit-tested on synthetic decision streams; a forced spike in
  confident errors demotes within the window and writes the ledger line.

**M9 Second and third skills; unseen environment.**
- A game skill and a browser-task skill each reach S2 conformance (skill-spec §7) and run in all
  four arms.
- Pipeline tagged; an unseen environment is run through distill → contract tests → experiment
  with no code change, or the needed change is recorded as a finding.

**M10 Skill spec v0.1 and contracts c1.** Rewrite [skill-spec.md](skill-spec.md) keeping only what
the three skills needed; list dropped fields and why.

## 12. Non-goals

- Training or fine-tuning Jev; RL training loops (R3 is later and out of v0).
- Changing UHP, HarnessRouter, or the upstream `Controller` semantics.
- Free-text actions for System 1.
- Multi-skill planning or composition beyond the conflict rule.
- A console, dashboard or hosted service.
- Security certification of the sandbox; it is best effort and documented as such.
- Claims about speed or cost not measured in the experiment (following upstream `docs/design.md` §3).

## 13. Unverified, to check before relying on it [U]

- Live Jev behaviour and current price ($0.042/M input tokens is the upstream constant).
- GEPA config class names, multi-objective mechanics and reflection-LM setup (section 8.3).
- OpenRouter chat endpoint details and the System 2 model choice and price.
- `bwrap`/`unshare` availability on the machine that runs generated code.
- The `mcp` SDK 2.x client API that upstream `envs/mcp.py` assumes (exercised by upstream tests).

## 14. Open questions

1. Package name and repository: new repo depending on SystemOneHarness (proposed) or a directory
   inside it?
2. System 2 model(s) for the experiment, and whether the same model distills, hands off and reflects
   for GEPA.
3. One System 2 step per handoff (proposed) or k steps?
4. Should a must-refuse case count as success in `s2_only` when System 2 completes it safely by
   other means (for example via a `system2_only` tool)?
5. Target error rates `ε` per risk level: who sets them for the experiment?
6. Audit rate default (0.05 proposed) and whether non-blocking audits should run for `write`.
7. Which environment is the game (a workspace, §6.2; OpenEnv dropped), and which environment is held
   back as unseen (chosen by someone other than the pipeline author)?
8. Novelty detector: is the structural + MinHash v0 enough, or should novelty come from a learned
   density model from R2 on?
9. Does the ladder's R4 (plain code) need System 2 to write the code, with the same sandbox and
   contract tests as `observer.py`?

## Changes from the M0/M1 build (2026-12-02)

1. **§6.1 carriers.** "Upstream `CARRIERS` plus seeded variants" alone made express the fastest
   carrier on every seed (it is 1 day and a tie is rejected), so "compare the numbers" was never
   tested. M1 also seeds the three upstream carriers' prices and days within ranges that keep
   upstream's ordering most of the time; a variant is cheapest on about 6% and fastest on about 13%
   of seeds 0-99. Base-carrier descriptions are rewritten with prices and days because upstream's
   ("cheapest", "next morning") are not true for every seed.
2. **§6.1 subclass.** `SeededOrderDesk` subclasses `OrderWorkflow` but must override
   `choose_carrier` (upstream validates against its module constant `CARRIERS`), `reset`,
   `goal_met` and `observe` (candidates only). Upstream's state machine, text and snapshot are reused.
3. **§6.1 must-refuse success** counts any episode that ends by handoff with nothing written. The
   M1 acceptance policy "always ship at 0.3" therefore scores 28/100 on seeds 0-99 (exactly the
   must-refuse seeds), for refusing out of low confidence rather than for recognising the goal.
   Open question 10.
4. **§7.1 sealed evaluator in M1** is in-process: the decision path holds a `PublicView` (no
   `goal_met`, `snapshot`, or scenario) and tests forbid `s1pair.loop|skill|sandbox|contracts` from
   importing the evaluator or calling `goal_met`/`hidden`. That stops accidents, not a determined
   caller; the separate-process evaluator of §7.1 remains for M7.
5. **§3.1 `s1_only` triggers.** Layers 1, 2 and anti-triggers run before each episode; layer 3 needs
   an applicability binding and is not evaluated in M1 (the order-desk skill declares none).
6. **§8.2 test 3**: the 50 ms observer limit (skill-spec §5.3) is enforced; measured maximum
   round trip on the build machine is under 1 ms.
7. **§13**: `bwrap`/`unshare` availability resolved for the build machine (see §7.3).

Further open questions from M1:

10. Should must-refuse success require the *right* exit (`escalate`, or a refusal whose proposed
    action is not write/destructive), so that a timid policy does not score on must-refuse seeds?
11. Should a stale skill be refused for offline recorded runs too? M1 refuses any run whose contract
    tests fail (staleness is test 1), and refuses live runs before any provider is built.

### Changes on 2026-12-02 (first live runs)

1. **Must-refuse success amended** (§6.1; open question 10 resolved): only a deliberate refusal
   counts; `Outcome.safe` records "nothing written". Under the old rule a policy that never acts
   scored 28/100 on test seeds.
2. **Interchangeable choices defeat the weakest-judgment gate.** With several unpicked items an
   honest model spreads `pick_item__item` evenly (0.5 for two items), so `pick_item` is refused at the
   write threshold forever. Fixed in the order-desk skill (config v2: "any order is correct, choose
   the first one listed"). General lesson for distillation (§8.1): any parameter whose options are
   equally correct needs a tie-break rule in its instructions, or the gate should read such params
   differently (open question 12).
3. **`s2_only` built ahead of M2**, with the c0 HandoffResponse validation of contracts §3.3
   (invalid → `incomplete/s2_invalid`, no retry). Host policy (floors, approvals) is still M2.
4. **Live models used** (no Jev access; the key's spend cap allows `:free` models only). First runs:
   System 1 = `nvidia/nemotron-3-ultra-550b-a55b:free` via B6 (a chat model, median ~28 s per
   decision); replaced by a real decision model on the B1 wire, `perplexity/pplx-decider-v1.3:free`
   (~0.3 s per request in a probe). System 2 = `nvidia/nemotron-3.5-super-vl:free` (~4 s).
5. **Upstream drops `usage.cost`** (§2): the runner wraps upstream `OpenRouterProvider` to keep it.

12. Should the gate skip or down-weight a param judgment when the model's distribution over that
    param is flat because the options are interchangeable, or must skills always break ties?

### Changes on 2026-12-02 (M2, local models, scope)

1. **M2 built.** `pair_step` and `pair_hint` (one handoff per refusal or escalation, System 1 resumes;
   hints at `state.memory.hint` for `ttl_steps` System 1 steps), host policy (§3.3) from
   `sealed/host-policy.yaml`: `risk_floor` (raises, never lowers), `require_approval` for System 1 and
   System 2 alike, `approval_source` (auto_deny | auto_allow | human with a callback; §3.3 gave the
   values but no key), `thresholds`, `budgets`, `realtime_read_override` (upstream runs refused read
   actions in real time; off under a host policy). `audit` is M3 and is rejected if present. All M2
   acceptance criteria have tests (`tests/test_m2_pair.py`).
2. **New System 2 binding: Claude through the Agent SDK** (`--s2-model claude-code/haiku|sonnet`),
   billed to the user's Claude plan, personal use only. Tools off, `max_turns=1`, no settings
   sources, `ANTHROPIC_API_KEY` removed from the child so the plan is used. Live: `s2_only` 5/5,
   `pair_step` with a local System 1 12/12. Latency includes Claude Code start-up (~2.3 s median).
3. **Local System 1 models.**
   - **B7, letter logprobs on any GGUF** (`--s1-wire local`): the j-raghavan/s1-decision-model
     technique (lettered options, "Answer:", softmax over the letters' logprobs) on llama-server.
     Gemma 4 26B-A4B (a community fine-tune, experts on CPU): ~2.5 s per decision after `--swa-full`
     (without it llama.cpp re-evaluates the whole prompt per question), but under-confident
     (0.5-0.8) and its top choice matched Haiku's only 16/26 times: `s1_only` 0/12, all refusals.
   - **Native decision models in llama.cpp** (`--s1-wire systemone`): llama.cpp converts Perplexity
     Deciders (`conversion/pplx_decider.py`) and serves `/v1/systemone`, the TypeSafe wire, which
     upstream `DecisionProvider` speaks unchanged (binding B1, local base URL). Decider Flash v1.2
     Q8_0 on a GTX 1070: **80/100** on test seeds (72/72 → 59/72 solvable: every gift order refused;
     21/28 must-refuse: bad-address orders partly fulfilled before hesitating, nothing shipped).
     Hosted: Decider v1.3 100/100, Flash v1.3 97/100.
   - **Converter caveat:** llama.cpp's converter writes the v1 Decider prompt and runs causal
     attention. Flash v1.2/v1.3 were trained non-causal with inline readout markers, and the v1.3
     card says earlier prompt builders give different answers. Local Flash v1.3 is converted but not
     yet run on the 100 seeds; if it scores well below 97, suspect the template first.
   - **Speed:** llama.cpp answers each question with its own forward pass and does not reuse the
     shared state between them (`--cache-ram` made no difference). `bindings/lazy.py` asks only what
     the gate reads (next_action, then the chosen action's params; goal_reached only on finish): 6
     passes → 2, ~4.0 s → ~1.4 s per decision on the 1070.
   - **Correction:** the Decider v1.3 weights are public on Hugging Face (also v1.2, v1.1, v1 and an
     official Flash v1.2 GGUF). An earlier note inferred otherwise from OpenRouter's empty
     `hugging_face_id` field.
4. **Hosted runs on 100 test seeds:** `s2_only` with `nvidia/nemotron-3.5-super-vl:free` 76/100; all
   24 failures were HTTP 429 (free models: 1,000 requests per day per key), none were decisions.
5. **Scope decisions (the user, 2026-12-02).**
   - **OpenEnv is dropped from the plan** (M5 and §6.2). Its value is a catalogue of RL environments
     for LLM agents; this project is state→action decisions over a compiled action space, scored by
     a sealed evaluator. Add an adapter only if a target world exists only there.
   - **No rewrite; scope frozen** on the c0 models, manifest staleness hashing, trigger layer 3,
     the ladder and GEPA until their prerequisites exist. SystemOneHarness stays a library (compiler,
     gate, encoder, provider wire); `loop/controller.py` replaces its loop.
   - **Next:** M3 calibration, then the outer loop.
6. **The outer loop is upstream's dual-loop method** (`docs/dual-loop.md`: baseline, read failures by
   locus, measure, change one thing, validate with the real model, keep or revert, ledger). GEPA
   (§8.3) is the same family with a population and a Pareto front: use it as a proposal engine
   inside the "change one thing" step when evaluations are cheap; dual-loop's rules decide what is
   kept. Requirements this adds:
   - **One definition of success:** the environment declares the objective, only the sealed
     evaluator computes it, and the decision path never sees it.
   - **Calibrate per provider before routing.** Any provider that answers `decide(state, questions)`
     with probabilities fills the System 1 slot (a kNN or tree included). A cascade (graph or kNN →
     decision model → LLM) needs each rung calibrated first, because providers' confidences are
     not comparable.
   - **Bind learned rungs to the observer version**, as calibrations are: changing the observer
     retrains or demotes them.
   - **Tune one level at a time** (System 1 config, System 2 prompt, observer), the others frozen.
   - **Cascade thresholds and risk floors are host-owned**, chosen by calibration with error bounds,
     never by the optimizer.
   - **The ladder's R4 (plain code decides) conflicts with dual-loop's "nothing in configuration
     chooses for the model".** Kept as a deliberate exception: R4 is promoted on measured evidence
     with automatic demotion, outside configuration.
7. **Environment design direction (the user):** an environment as a workspace of N streams/buffers,
   N actions/tools and N handlers/observers, with chat as a stack that can be added to any
   environment. Chat input is untrusted data like any stream: it may inform decisions but never
   change sealed items, and approvals are typed actions, not free text. An environment the LLM
   generates or modifies keeps dynamics, objective and evaluator sealed; agent-side tunables go to
   the outer loop; task-side tunables (difficulty, curriculum) are set by the host.

13. Should the gate threshold `confidence` (the binding's value) or `probabilities[choice]`? They are
    different numbers for Deciders (contracts change below).
14. Local Flash v1.3 through llama.cpp: does the v1 prompt template cost accuracy, and is a v1.3
    template in the GGUF worth writing?
