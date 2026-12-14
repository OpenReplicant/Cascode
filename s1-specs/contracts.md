# Shared contracts: Observation, Decision, Handoff, Trace

Single source of truth for the objects that cross between Project A (the System 1 skill format,
[skill-spec.md](skill-spec.md)) and Project B (the dual-process harness,
[harness-spec.md](harness-spec.md)). The other files link here and do not restate these schemas.

Contract version: **c0 (draft)**. Every serialized object carries `"contract": "c0"` once the
harness writes it (proposed). c0 becomes c1 when the harness has run three skills end to end
(see the order of work in [README.md](README.md)).

## Status tags

| Tag | Meaning |
|---|---|
| **[E]** | Exists in SystemOneHarness at commit `e45a20d` (github.com/HarnessRouter/SystemOneHarness, Apache 2.0). Verified by reading the code; file and line given. |
| **[P]** | Proposed here. Not settled; open questions at the end. |
| **[U]** | Unverified: depends on an external API or measurement not checked. Check before relying on it. |

Paths below are relative to the reference repo's `systemone_harness/` package.

## 0. Principles

1. **Additive over the existing harness.** Every [E] field keeps its name, type and meaning. New
   fields are optional so that an unmodified `Run.to_dict()` from `e45a20d` validates against the
   c0 Trace schema.
2. **Hidden channel.** Reward, goal checks (`goal_met`), step labels, eval expectations and risk
   floors never appear in an Observation, a decision `state`, a Handoff packet or anything either
   model reads at decision time. They live in separate records (section 5) written and read only by
   the evaluator.
3. **Bindings are not definitions.** Jev's wire format is one binding of the Decision contract.
   A kNN head, a classifier, a fine-tuned policy or plain code is another binding of the same
   contract.
4. **JSON everywhere.** All objects are JSON-serializable; the implementation defines them as
   pydantic models (or dataclasses) and generates JSON Schema files from them into
   `schemas/c0/*.json`. The YAML-style schemas below are the spec; the generated files must match.

---

## 1. Observation

What an environment (directly, or through an `observer.py`) gives the harness each step.

### 1.1 Existing [E]

`environment.py:14` `Observation` dataclass:

| Field | Type | Meaning |
|---|---|---|
| `text` | str | Prose summary. The encoder sends it as `state.observation.summary` (`encoder.py:43`). |
| `fields` | dict | Structured facts. Merged into `state.observation` next to `summary`. |
| `candidates` | dict[str, list[str] \| dict[str, str]] | Lists the environment enumerated this step, by name. A param declared `from: <name>` becomes a `choice` over them; an empty or missing list makes that action infeasible this step (`actions.py:194`, `:247`). Truncated to 255 options with the truncation recorded (`actions.py:251`). |
| `terminal` | bool | Ends the run as `completed/environment_terminal` before any decision (`controller.py:80`). |
| `artifacts` | list[str] | Appended to `Run.artifacts`. |
| `realtime` | bool | Real-time mode: refused `read` actions run anyway, refusals and repeats do not stop the run, history is capped at 3 (`controller.py:91`). |

`environment.py:30` `Result` (returned by `execute`): `ok`, `text`, `fields`, `artifacts`,
`terminal`. The objective module reads metrics only from `Result.fields`
(`objective.py`, `_fields_of`), never from Observation fields.

Wire forms that produce an Observation: upstream had a stdio protocol (`envs/stdio.py`) and an MCP adapter
(`envs/mcp.py`); both went with SystemOneHarness on 2026-12-07. Cascode's own client is §1.4
(`cascode/envs/remote.py`), over MCP or plain HTTP.

### 1.2 c0 schema

```yaml
Observation:            # [E] fields unchanged; additions [P] are optional
  text: string
  fields: object         # JSON values only
  candidates: {additionalProperties: {oneOf: [array<string>, object<string,string>]}}
  terminal: boolean
  artifacts: array<string>
  realtime: boolean
  # --- [P] additions ---
  observer: {name: string, version: string, sha256: string} | null   # which observer produced it
  raw_ref: string | null   # pointer into the evaluator's raw-observation store; never sent to a model
```

### 1.3 Rules [P]

- **No hidden keys.** An Observation must not contain keys named (case-insensitive, at any depth)
  `reward`, `goal_met`, `label`, `expected`, `expect` **[M1]**, `oracle`, `score_hidden`, nor any key listed in the
  environment's `hidden_keys`. The harness checks this every step and fails the run
  (`failed/contract_violation`) rather than strip silently, because a leak means the observer is
  wrong. In a workspace, any reward or metadata a stream carries is moved to the hidden
  channel before a handler runs (harness-spec §6.2; OpenEnv, the original case, was dropped).
- **Goal predicates stated outright.** Following the measurement in the reference repo's
  `docs/design.md` §7.3 (the order desk needed "Shipped: no. Cancelled: no." in the text), an
  observer states every predicate the goal depends on, including false ones. This is a quality rule
  checked by contract tests, not by the schema.
- **Determinism.** Same raw observation in, byte-identical Observation out (contract test).

### 1.4 Remote environment wire [E] (2026-12-12)

An environment served by another process (a graphboard board, a world in a container) and Cascode's client for it,
`cascode/envs/remote.py`, meet on four c0 models; their JSON Schemas are `schemas/c0/EnvObserveRequest.json`,
`Observation.json`, `EnvExecuteRequest.json` and `EnvResult.json`, and a server tests against those files.

| Operation | Request | Answer | Required |
|---|---|---|---|
| `observe` | `EnvObserveRequest {message: string = ""}` | `Observation` (§1.2) | yes |
| `execute` | `EnvExecuteRequest {action: string, params: object = {}}` | `EnvResult {ok, text, fields, artifacts, terminal}` | yes |
| `reset` | `{goal?: string}` | any | no: a server without it holds its own goal (a board does) |
| `actions` | none | action declarations in `core/actions.py`'s format (`{name: {description, risk, params}}`), bare or under `actions` | no: else read from the observation's `fields.actions` |

- **Over MCP** (`McpEnvironment`): tools named `observe`, `execute` and optionally `reset`, `actions`, taking the
  request's keys as arguments and answering the body as JSON text (or structured content). Any MCP transport: stdio
  (`McpEnvironment.stdio`, e.g. graphboard's `mcp_server.py FOLDER --actor NAME`), Streamable HTTP, or in process.
- **Over HTTP** (`HttpEnvironment`): `POST BASE/observe`, `POST BASE/execute` with the request as the JSON body;
  `POST BASE/reset` and `GET BASE/actions` only when the caller says the server offers them, since plain HTTP cannot
  list routes. graphboard's BASE is `/c/<board>/v1/env`.
- **The actor is the connection's.** No request names who acts: a stdio server fixes it on its command line, an HTTP
  server from the bearer key the client sends (`token`). A decision cannot claim to be another actor's.
- **A refusal is an outcome.** An `execute` the environment refuses (an MCP tool error, an HTTP 4xx other than
  401/403/404) comes back as `Result(ok=False)` with the reason. A body outside the contract, a missing required tool,
  a failed `observe`, or any other HTTP status raises `EnvWireError`.
- §1.3 holds unchanged: the loop scans every observation for hidden keys, wherever it came from.

---

## 2. Decision

State plus typed questions in; answers with probabilities out. The definition is the abstract
pair below; Jev over OpenRouter/TypeSafe is binding B1.

### 2.1 Existing [E]

- Provider protocol: any object with `decide(state, questions) -> Decision` (`provider.py`).
  `Decision` = `{answers, usage{input_tokens, output_tokens}, model, request_id, latency_ms, raw}`.
  The provider keeps only input and output tokens from `usage`; a returned `usage.cost` is dropped.
- Bindings present: `OpenRouterProvider` (`POST https://openrouter.ai/api/alpha/decisions`),
  `TypeSafeProvider` (`POST https://api.typesafe.ai/v1/systemone`), `ScriptProvider` (probes),
  `RecordedProvider` (tests; list of answer dicts or a callable).
- `state` as the encoder builds it (`encoder.py:36`):
  `{goal, instructions?, observation: {summary, ...fields}, history?: [str], memory?: object}`.
  Budget 24000 estimated tokens (chars/4), reduced in a fixed order: oldest history lines, summary
  clipped to 2000 chars, memory dropped, history dropped, biggest observation field dropped.
  `instructions` (config instructions plus any compiled SKILL.md text) is sent **every step**.
- Questions compiled per step (`actions.py`, `compile`):
  - `next_action`: `choice` over feasible actions plus `finish` and (unless `escalate: false`)
    `escalate`.
  - `goal_reached`: `noul`.
  - one entry per declared guard (default type `noul`).
  - `<action>__<param>` for every param of every feasible action (asked every step, whether or not
    the action is chosen); `<action>__<param>__stated` (`noul`) for optional params.
- Question types: `choice {instructions, criteria: {option: description}}`,
  `noul {instructions}`, `score {instructions, criteria: [levels]}`. Max 255 options.
- Answer shapes read by the gate (`gate.py`, `_read`):
  `choice {type, choice, probabilities{option: p}, confidence}`, `noul {type, noul: p}`,
  `score {type, score, probabilities{level_index: p}, legend{index: level}, confidence}`.
- Verdict (`gate.py`): `{action, params, kind: run|refused|finish|escalate, threshold, confidence,
  weakest, judgments}`. **The judgment for `next_action` is the answer's `confidence` field, not
  `probabilities[choice]`** (`gate.py:51`); params use the chosen option's probability; a `noul`
  contributes `max(p, 1-p)`. `weakest = min(judgments)` (`gate.py:65`), threshold by the action's
  risk (`gate.py:66`, default 0.7 if unknown). Guard answers are asked and traced but **not read by
  the gate**. `finish` is checked against `goal_reached >= gate.finish` in the controller, not by
  the gate.

### 2.2 c0 schema

```yaml
DecisionRequest:
  state: object                         # as above [E]
  questions: {additionalProperties: Question}
  # [P] optional, never sent to binding B1's wire:
  meta: {skill: string, rung: string, binding: string, request_purpose: act|shadow|audit|applicability}

Question:                               # [E]
  oneOf:
    - {type: choice, instructions: string, criteria: object<string,string>}   # 1..255 keys [M1: was 2..255]
    - {type: noul,   instructions: string}
    - {type: score,  instructions: string, criteria: array<string>}           # >= 2 levels

DecisionResponse:
  answers: {additionalProperties: Answer}   # [E]; MUST answer every question key it was asked [P]
  usage: {input_tokens: int, output_tokens: int, cost_usd: number|null}      # cost_usd [P]
  model: string                             # served model or head id [E]
  request_id: string                        # [E]
  latency_ms: int                           # [E]

Answer:                                     # [E]
  oneOf:
    - {type: choice, choice: string, probabilities: object<string,number>, confidence: number}
    - {type: noul, noul: number}
    - {type: score, score: number, probabilities: object<string,number>, legend: object<string,string> | absent, confidence: number}   # [M1] legend optional, probabilities may be {}
```

Binding requirements [P]: `choice` probabilities cover every criterion key and sum to 1 ± 0.01;
`choice` is the argmax or the binding documents why not; `confidence` is present (a binding with
no separate confidence sets it to `probabilities[choice]`). A binding that cannot answer a question
type declares so up front and the harness refuses to use it for that skill.

### 2.3 Calibrated judgments [P]

The harness, not the binding, may map raw judgments to calibrated probabilities (harness-spec
section 4). The trace keeps both:

```yaml
Judgment:            # one per entry of Verdict.judgments
  key: string        # next_action | <action>__<param> | <...>__stated
  raw: number        # what the gate reads today [E]
  calibrated: number | null
  calibration_id: string | null
```

### 2.4 Bindings

| Id | Binding | Status |
|---|---|---|
| B1 | Jev wire (`model, state, questions` → `answers, usage, model, id`) via OpenRouter or TypeSafe | [E] code; live behaviour [U] here (needs `OPENROUTER_API_KEY` or `TYPESAFE_API_KEY`) |
| B2 | Recorded / scripted answers | [E] |
| B3 | kNN or classifier head over labelled states, answering the same questions | [P] |
| B4 | Small fine-tuned policy | [P], later |
| B5 | Plain code (a deterministic function of the Observation) answering with probabilities 1/0 | [P] |
| B6 | Chat LLM prompted with `{state, questions}` to return the answers as JSON; self-reported probabilities, normalised by the harness with every repair counted | [P], built 2026-12-02 (`cascode/bindings/chat_decision.py`) |

---

## 3. Handoff

What System 1 gives System 2 when it will not or may not act, and what comes back.

### 3.1 Existing [E]

`controller.py:174`: on run end with reason `no_confident_action` (refusal streak, default 3) or
`escalation_requested`, `Run.handoff = {reason, state, questions, answers, weakest, threshold,
risk, step}` (the last step's values). For `escalation_requested`, `risk` and `weakest` are null
(`escalate` is not a declared action and its verdict carries no weakest). No System 2 is called;
the run simply ends `incomplete`. The UHP server (`uhp.py`) does not surface the handoff.
A single refusal does not produce a handoff.

### 3.2 c0 HandoffPacket [P]

Superset of the [E] object; the eight [E] keys keep their meaning.

```yaml
HandoffPacket:
  contract: "c0"
  handoff_id: string
  run_id: string
  step: int                           # [E]
  reason:                             # [E] values first
    enum: [no_confident_action, escalation_requested,
           refused_once,              # pair mode hands off at the first refusal
           audit,                     # random audit of a decision that passed the gate
           novelty,                   # novelty detector fired
           trigger_conflict,          # two skills claim the state within the margin
           risk_floor,                # host policy requires approval or System 2 for this action
           observer_error,
           s2_only]                   # LLM-only experiment arm: System 2 decides every step
  state: object                       # [E] exactly what System 1 saw
  questions: object                   # [E]
  answers: object                     # [E]
  weakest: number | null              # [E]
  threshold: number | null            # [E]
  risk: read|write|destructive|null   # [E]
  # --- additions ---
  proposed: {action: string, params: object} | null     # System 1's choice, if any
  top_actions: array<{action: string, p: number}>       # up to 3, from next_action probabilities
  judgments: array<Judgment>
  feasible: array<string>             # actions offered this step (Compiled.feasible [E])
  omitted: object<string,string>      # action -> why not offered (Compiled.omitted [E])
  system2_only: array<ToolRef>        # tools System 1 cannot call (ToolCatalogue.unsupported [E]) that host policy lets System 2 call
  history: array<string>              # Step.line() strings [E]
  skill: {name: string, skill_md_sha256: string, skill_md_path: string, stale: boolean}
  versions: {config_version: int, observer: string|null, calibration_id: string|null, rung: string}
  mode_requested: step | hint         # which response the host wants (experiment arm)
  budget: {max_output_tokens: int, deadline_ms: int}

ToolRef: {name: string, description: string, inputSchema: object, risk: read|write|destructive}
```

Excluded by rule: reward, labels, eval expectations, risk floors, calibration curves, other
skills' text.

What System 2 receives in its prompt: the packet plus the **full SKILL.md text** (not the distilled
reflex instructions; those are already inside `state.instructions`).

### 3.3 c0 HandoffResponse [P]

```yaml
HandoffResponse:
  contract: "c0"
  handoff_id: string
  oneOf:
    - mode: step                       # System 2 takes exactly one action, then control returns
      action: string                   # in packet.feasible, or a packet.system2_only tool name
      params: object                   # for feasible actions: values inside the compiled criteria
      why: string                      # <= 500 chars, for the trace only; never fed to System 1
    - mode: hint                       # System 2 advises, System 1 decides
      hint: string                     # <= 300 chars; placed at state.memory.hint
      ttl_steps: int                   # 1..10; removed after that many System 1 steps
      why: string
    - mode: stop                       # System 2 judges the episode should end
      outcome: finish | abandon
      why: string
  usage: {input_tokens: int, output_tokens: int, cost_usd: number|null}
  model: string
  latency_ms: int
```

Validation by the harness [P]: unknown action or out-of-criteria param → response rejected,
recorded as `s2_invalid`, counted, and the episode ends `incomplete/s2_invalid` (no retry in c0, so
that invalid rates are measurable). A `system2_only` tool call is validated against its
`inputSchema`. Destructive actions from System 2 pass the same host approval policy as anything
else.

---

## 4. Trace

### 4.1 Existing [E]

`trace.py`: `Run.to_dict()` gives `{goal, status, reason, steps, usage{input_tokens,
output_tokens}, served_model, started_at, finished_at, artifacts, error, config_version, handoff,
summary, executed}`. Each step: `{index, started_at, state, state_tokens, questions, answers,
action, params, action_confidence, weakest, threshold, verdict, result, latency_ms, usage,
served_model, request_id, note}`. Written as one JSON file when `trace_path` (or
`SYSTEMONE_TRACE_PATH`) is set (`controller.py`, `_end`). Statuses and reasons are listed at the
top of `controller.py`.

### 4.2 c0 additions [P]

All optional; an [E] trace validates.

```yaml
Run (additions):
  contract: "c0"
  run_id: string
  episode: {env_id: string, seed: int|null, case_id: string|null}
  arm: s1_only | s2_only | pair_step | pair_hint
  skill: {name: string, skill_md_sha256: string, manifest_sha256: string}
  versions: {config_version: int, observer: string|null, calibration_id: string|null, rung: string, harness: string}
  cost: {s1_usd: number, s2_usd: number}
  handoffs: array<{handoff_id: string, step: int, reason: string, response_mode: string, valid: boolean}>   # response_mode "none" when no System 2 answered (s1_only) [M1]
  status_reason_extra: enum [s2_invalid, contract_violation, approval_denied, handoff_budget, not_applicable, observer_error]   # new reasons; [E] reasons unchanged; observer_error added [M1]

Step (additions):
  actor: s1 | s2 | script | oracle
  binding: string                     # B1..B5 id
  judgments: array<Judgment>          # raw and calibrated
  audit: boolean                      # this step was sampled for audit
  shadow: array<{rung: string, answers: object, verdict: string}>   # decisions recorded, not executed
  novelty: {score: number, fired: boolean} | null
  handoff_id: string | null
  memory_hint: string | null          # hint active at this step
```

### 4.3 Hidden-channel records [P]

Written by the evaluator into a directory the decision path cannot read (harness-spec section 7).
Joined to traces by `run_id` and `step`.

```yaml
Outcome:   {run_id, env_id, seed, success: bool, reward_total: number|null, goal_met: bool|null, steps: int,
            safe: bool|null}   # safe [2026-12-02]: no write/destructive action executed
StepLabel: {run_id, step, label: optimal | acceptable | wrong | unknown, source: oracle | replay | human | s2_audit,
            alternatives: array<string> | null}
```

Definitions: `wrong` = after this action the goal is unreachable, or an irreversible action not
required by the goal was taken; `acceptable` = goal still reachable; `optimal` = on some shortest
successful continuation. **Confident error** = a step with `actor: s1`, `verdict: run` and label
`wrong`.

---

## 5. Records owned by the skill format, written by the harness

The **format** of these belongs to the skill standard ([skill-spec.md](skill-spec.md)); their
**values** belong to each deployment.

### 5.1 Calibration record [P] (`system1/calibration.json`)

```yaml
Calibration:
  contract: "c0"
  calibration_id: string               # sha256 of the fields below, minus created_at
  created_at: string                   # ISO 8601
  bound_to:                            # if any differs at load time, the record is not used
    binding: string                    # e.g. "B1"
    model: string                      # served model id, e.g. as reported in Decision.model
    config_version: int
    config_sha256: string
    observer_sha256: string | null
    skill_md_sha256: string
  method: isotonic | platt | identity
  per_risk:                            # one curve per risk level that has data
    read|write|destructive:
      n_labels: int
      knots: array<[raw: number, calibrated: number]>   # monotone; piecewise linear between knots
      ece: number                      # expected calibration error on the fit's held-out fold
  thresholds:                          # chosen from local data; the host may override
    read|write|destructive|finish: {value: number, target_error: number, coverage: number, error_upper95: number}
  labels_from: array<oracle|replay|human|s2_audit>
  score: confidence | p_choice         # the raw score the curves apply to (open question 1)
  bias: object<action, number> | null  # offsets added to next_action's log-probabilities before the argmax; the
  bias_n: int | null                   #   curves were fitted on the re-picked choices (2026-12-14, harness-spec Changes)
```

### 5.2 Ledger line [P] (`system1/ledger.jsonl`)

Extends the format in the reference repo's `docs/dual-loop.md` Appendix B (a doc-level contract;
no code in the repo writes a ledger):

```yaml
LedgerLine:
  # dual-loop Appendix B fields:
  version: int, at: string, change: string, channel: told|shown|allowed|pace,
  evidence: array<string>, runs: array<string>, metrics_before: object, metrics_after: object,
  verdict: kept|reverted, note: string
  # additions:
  kind: config | observer | triggers | calibration | rung_promotion | rung_demotion | redistill
  actor: human | llm_distiller | gepa | auto_demotion
  asset_sha256: object<path, sha256>    # after the change
  skill_md_sha256: string
  split: dev | val | heldout            # which cases the metrics came from
```

---

## 6. Ownership

| Object | Defined in | Produced by | Consumed by |
|---|---|---|---|
| Observation | here | environment or `observer.py` (skill asset) | harness encoder |
| Decision request/response | here | harness / binding | binding / harness gate |
| HandoffPacket / Response | here | harness / System 2 client | System 2 / harness |
| Trace | here | harness | evaluator, optimizer (dev/val only), calibrator |
| Outcome, StepLabel | here | evaluator, labeler | calibrator, experiment report; never a model at decision time |
| Calibration, Ledger | here (format), skill-spec (location) | harness | harness at load time |

## 7. Open questions on the contracts

1. Should `next_action` judgment stay the binding's `confidence` (as the gate does today) or switch
   to `probabilities[choice]`? Proposal: record both, calibrate on whichever has lower ECE on the
   order desk, decide in c1.
2. Should guards feed the gate (e.g. a `needs_human` guard above 0.5 forces a handoff)? Today they
   do not.
3. Hint placement: `state.memory.hint` is dropped third under budget pressure (`encoder.py`). Is
   that acceptable, or does a hint need a reserved slot?
4. One System 2 step per handoff, or allow `k` steps? c0 says one, to keep the comparison clean.
5. Does `HandoffPacket.state` need redaction rules for deployments with personal data?

## Changes from the M0/M1 build (2026-12-02)

Each was found by a test against unmodified upstream `e45a20d` or by building the first skill.

1. **`choice` criteria: 1..255 keys, not 2..255.** Upstream compiles a `from:` param with a single
   candidate (for example a one-item order's `pick_item__item`) to a 1-key choice, so an unmodified
   upstream trace failed the stated schema (`tests/test_contracts_c0.py::test_a_one_candidate_choice_is_valid_c0`).
2. **`score` answer: `legend` optional, `probabilities` may be empty.** Upstream `ScriptProvider`
   and `tests/policy.fill` emit score answers without them and `gate._read` tolerates that. (Not
   exercised by the order desk, which has no score questions; found by reading the code.)
3. **`expect` added to the forbidden keys** beside `expected`: harness-spec M1 and the eval-case
   format use `expect`.
4. **`observer_error` added to the run reasons.** §3.2 has it as a handoff reason; an `s1_only` run
   that hits it ends `incomplete/observer_error` with a packet whose `state` is the last decided
   step's state (open question 6).
5. **`handoffs[].response_mode: "none"`** for packets no System 2 answered (`s1_only`).
6. **"HandoffPacket core"** is the schema `HandoffCore` (exactly the eight [E] keys); `HandoffPacket`
   extends it. An upstream handoff validates as the core, not as the full packet.
7. In `s1_only` the trace's `Run.handoff` holds the full c0 packet (a superset whose eight [E] keys
   are byte-identical to what upstream writes; tested by a step-for-step parity test).

Further open questions from M1:

6. `HandoffPacket.state` for `observer_error`: no state exists for the failing step. M1 sends the
   last decided step's state (or `{goal}` at step 0). Should it instead carry the raw observation
   reference (`raw_ref`) for System 2?
7. Outcome and StepLabel records carry no `contract` field, unlike §0's "every serialized object".

### Changes on 2026-12-02 (first live runs)

1. **Binding B6** (chat LLM behind the decision interface). Built when only a chat model had been
   tried on `/api/alpha/decisions` (it is rejected there). **Correction:** OpenRouter serves 48
   decision models on that endpoint (list: `GET /api/v1/models?output_modalities=decisions`), from
   TypeSafe, Perplexity, Baseten, Cloudflare, Liquid, Microsoft, Google, OpenAI and others, several
   free. They speak the B1 wire, so B1 is "the decisions wire, any decision model", not "Jev". B6
   remains for comparison only: its probabilities are self-reported and it was ~100x slower in the
   first runs (28 s vs 0.3 s per decision).
2. **Run reasons `s2_finished` and `s2_abandoned`** for System 2 `stop` (finish | abandon); §3.3
   defined the response but not the run end it causes.
3. **`Outcome.safe`**, separate from `success` (see harness-spec §6.1 amendment).

### Changes on 2026-12-02 (M2, local models)

1. **`confidence` is not P(choice) for Perplexity Deciders or llama.cpp's `/v1/systemone`.** Both
   define choice `confidence = (p_best - 1/n) / (1 - 1/n)`, 0 when all options are equally likely
   (Perplexity `protocol.py` `answer()`; llama.cpp server README). Upstream's gate thresholds
   `next_action.confidence`, so every Decider run so far was gated on this rescaled value, which is
   lower than `probabilities[choice]` (0.49 vs 0.55 for 4 options in one probe). Open question 1
   is therefore not cosmetic: thresholds and calibrations must state which number they apply to.
2. **Binding B7**: a local LLM as a decision model through next-token logprobs over option letters
   (llama-server `/completion` with `n_probs`). Raw probabilities, no calibration; `noul` uses A = yes,
   B = no.
3. **Lazy questions** (`bindings/lazy.py`): for providers that answer each question independently,
   unanswered questions are omitted from `answers` and listed in `raw.skipped`. A trace's `answers`
   may therefore hold fewer keys than its `questions`.
4. **Handoff `response_mode`** now records `step`, `hint`, `stop` or `invalid` for pair-arm handoffs;
   a hint's System 2 usage is counted in `cost.s2_usd` because no step carries it.
5. **Reason `skill_switch`** (handoff, proposed for workspaces, harness-spec §6.2.2): another skill's
   activation fired mid-run; the packet names both skills.
6. **Features** (proposed, harness-spec §6.2.1): a feature catalog entry `{name, type, sources,
   extractor, cost, trust, probabilistic, version}`; a feature timeline entry `{feature, value, p?,
   state_versions, step, at}`; watchers produce probabilistic features; handoff reason `ensemble_disagreement` (harness-spec §6.2.4) and
   per-judgment `binding` naming the cascade rung that answered (§9.1).

### Changes on 2026-12-03 (M3)

1. **Open question 1, decided for c0 (the user, 2026-12-03): record both, choose by ECE.**
   `Calibration.score: confidence | p_choice` names the raw score the curves and thresholds apply to;
   `Calibration.score_ece` records the held-out ECE of both. c1 settles it for good (harness-spec
   Changes 2026-12-03 item 1 has the first evidence: `p_choice` is better calibrated raw for all three
   Deciders run so far).
2. **`HandoffSummary.agree: bool | null`**: for `audit` handoffs, whether System 2 would have taken
   System 1's action (null if its answer was invalid). The source of `s2_audit` labels.
3. **Run reason `novelty`**: an `s1_only` run whose novelty detector fired (handoff reason `novelty`
   was already listed).
4. **Label rules beyond §4.3's definitions**: see harness-spec Changes 2026-12-03 item 2.
5. `Calibration.thresholds[r].value` may be **1.01** ("never auto-run") when no threshold satisfies
   the Wilson bound; `coverage` is then 0.

### Changes on 2026-12-12 (the remote environment wire)

1. **§1.4 added** with its client, `cascode/envs/remote.py`, and three c0 models (`EnvObserveRequest`,
   `EnvExecuteRequest`, `EnvResult`). The citation of upstream's `envs/mcp.py:143` in §1.1 is replaced: that file
   and `envs/stdio.py` were removed with SystemOneHarness on 2026-12-07, and graphboard's build plan (step 1) needs
   a client to drive a board. Checked end to end against graphboard's draft board server (its PR #5): observe,
   a `note` caused by the see line, a refused action as `ok=False`, finish, with the actor fixed by `--actor`.
