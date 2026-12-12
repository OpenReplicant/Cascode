# Module contracts (c1) [P]

Status: draft, 2026-12-03. Decided by the user the same day: SystemOneHarness is phased out, and
these contracts replace it. They are written for this project's direction, a standard for System 1
skills and a larger agent architecture (`architecture.md`), not for one reflex over one environment.
Implementation: `cascode/core/`. Tags as in the other specs.

## 0. How the switch happens

1. **Parity first.** Every module below starts as a re-implementation whose outputs equal upstream's
   on the same inputs: the compiled questions, the gate's verdicts, the encoded state, the trace
   dict, the decision wire's request body. Tests run both side by side while upstream is still
   installed (`tests/test_core_parity.py`). This keeps every recorded result, calibration binding and
   live-server request meaning the same thing.
2. **Switch** every import in `cascode/` and `tests/` to `cascode.core`.
3. **Then change on purpose.** Each deliberate departure from upstream (section 9) is its own change,
   recorded in this file's Changes section, with a test that fails before it.
4. **Remove** upstream from the runtime dependencies. It stays an optional `reference` extra for as
   long as the parity tests are useful, then goes.

## 1. Environment (world and port)

```python
class Environment(Protocol):
    profile: Profile
    def reset(self, goal: str | None = None) -> None: ...
    def observe(self) -> Observation: ...
    def execute(self, action: str, params: dict) -> Result: ...
    def raw(self) -> dict: ...              # what an observer receives; no reward, no goal check
    def close(self) -> None: ...
```

- `Observation(text, fields, candidates, terminal, artifacts, realtime)` and `Result(ok, text,
  fields, artifacts, terminal)`: same fields as upstream, our own types.
- **Candidates are the environment's one obligation to a System 1:** every value a parameter may take
  is enumerated by the environment (`{name: [values]}` or `{name: {value: description}}`).
- **Hidden side, evaluator only, never on the decision path:** `goal_met()`, reward, `snapshot()` /
  `restore()`, full state for display (e.g. BabyAI's `grid_text()`). The decision path holds a
  `PublicView` with `observe / execute / reset / raw` only.
- A **port** is an environment that connects to a world it does not own (a gym wrapper, MCP server,
  browser, microphone and speaker). Same contract. Composing ports is section 8.

## 2. Profile (the episode's shape)

Declared host-side by each environment, never by a skill. It holds what M9 found baked in as order-desk
assumptions (harness-spec "Changes ... M9 step 2", item 2).

```yaml
kind: workflow | game | realtime
refusal_possible: true        # are there goals the agent must refuse? (order desk yes, BabyAI no)
min_must_refuse_cases: 4      # contract test 6
ends_episode: [terminal]      # what ends an episode: terminal, max_steps, agent_stop
agent_may_stop: true          # may System 1 or System 2 end the episode by finishing? (a game: no)
stop_on_repeat: true          # same action, same observation, twice: stop (workflow) or a wasted step (game)
max_steps: 40
text_must_state: []           # predicates the observer text must state outright (contract test 3)
decision_budget_ms: null      # realtime: the most a decision may take before the world moves on
```

`cascode/experiment/envkit.py` is the first version of this. It moves into `cascode/core/profile.py`
with the switch.

## 3. Observer

`observe(raw: dict, goal: str, prev: dict | None) -> Observation-shaped dict`. Pure: standard library
allowlist, no I/O, clock or randomness; runs in the sandbox (`cascode/sandbox/`). Unchanged from c0.
Open [P]: a declared, read-only knowledge handle (`architecture.md` §4) instead of `prev` alone.

## 4. Action space and compiler

The declaration (`config.yaml: actions`) and its compiler into one `questions` map per step.

- Actions: `description`, `risk` (`read | write | destructive`), `params`. A parameter is one of
  `choices` (fixed set), `from` (an environment candidate list), `flag` (yes/no), `levels` (a scale).
  **A parameter that would need free text does not compile.** At most 255 options per question.
- Compiled per step: `next_action` (a choice over the feasible actions, `finish`, and `escalate` when
  enabled), `goal_reached` (yes/no), guards, and one question per parameter, keyed `<action>__<param>`.
  An action whose candidate list is empty is not feasible this step and is not offered. Disabled
  actions are never offered.
- Reserved names: `finish`, `escalate`, `next_action`, `goal_reached`.

## 5. Decider (System 1)

```python
class Decider(Protocol):
    model: str
    def decide(self, state: dict, questions: dict) -> Decision: ...
# Decision(answers, usage, model, request_id, latency_ms, raw); failures raise DeciderError
```

- Answers per question type: `choice` → `{choice, probabilities, confidence}`; `noul` → `{noul}`
  (P(yes)); `score` → `{score, probabilities, legend?}`.
- **The wire** (`POST <base><path>`, body `{model, state, questions}`, reply `{answers, usage, model,
  id}`; retries on 429, 529 and 5xx with backoff) is the one the local `/v1/systemone` server and
  OpenRouter's decisions endpoint speak. It is kept byte-compatible.
- Implementations: the HTTP wire, the B6 chat binding, the B7 letter-logprob binding, recorded and
  scripted deciders for tests. Anything that answers with probabilities fills the slot (a kNN, a
  tree, the graph reasoner), once calibrated.

## 6. Gate

`judge(answers, compiled, space) -> Verdict(action, params, kind, threshold, confidence, weakest,
judgments)`, kind `run | refused | finish | escalate`. The measure is the weakest judgment the action
depends on (the action's probability and each parameter's), against the threshold for the action's
risk. Calibration (`cascode/calibration/`) maps raw scores to calibrated ones before the gate; the
host policy owns thresholds and risk floors.

## 7. Encoder and trace

- **Encoder:** `encode(goal, observation, steps, memory, task_instructions) -> Encoded(state, tokens,
  truncations)`. The state is `{goal, instructions?, observation: {summary, **fields}, history?,
  memory?}`, within a token budget. When it is over budget it drops the oldest history lines, then
  clips the summary, drops memory, drops history, and finally drops the largest observation fields.
- **Trace:** `Run` and `Step` as in c0 (contracts.md), our own types. `Step.line()` is the history line.

## 8. Composition [P, later]

A skill binds to **capabilities**, not environment ids: "text descriptions of a grid view", "an
order-state record", "speech events in, speak out". A composed environment is a world plus ports, and
it declares the capabilities and the profile of the whole. Example target: the order desk by voice
(`architecture.md` §6). Not part of the first switch.

## 9. Deliberate departures from upstream (after the switch)

Each is a separate, recorded change:

1. **Parameterless actions in System 2's packet.** The packet should give each action's parameter
   questions under that action, and say plainly that an action without parameters takes `{}`. Upstream
   framing put `next_action` beside the parameter questions, and Haiku put it into `params` (M9).
2. **Separate the reflex's text from System 2's.** `config.yaml: instructions` is for System 1. System
   2 reads SKILL.md. Today both arrive in System 2's packet through the encoded state.
3. **The profile replaces the hard-coded rules**: the repeat rule, the handoff budget for `s2_only`,
   the contract-test strings and minimums, and whether the agent may stop.
4. **No compiling of SKILL.md into the instructions** (upstream's `Config.compile_skills`). This
   project never used it; it is not carried over.
5. **The objective** (what upstream's `objective.py` declares: pass, failure, ordered metrics, locus)
   is reimplemented as part of the sealed evaluator side when the outer loop needs it.

## Changes

### 2026-12-03: the switch (steps 1-4 of §0)

1. **`cascode/core/`** implements sections 1 and 4-7: `env.py` (Observation, Result, Environment),
   `actions.py` (declaration and compiler), `gate.py`, `encoder.py`, `trace.py`, `decider.py` (the
   wire, OpenRouter, recorded), `config.py` (no SKILL.md compiling), `util.py`. About 600 lines.
   `cascode/envs/order_desk_world.py` replaces upstream's `OrderWorkflow`, and `SeededOrderDesk` lost
   two overrides that only existed to work around upstream's fixed carrier list.
2. **Parity, proven against golden files** written from upstream before the switch
   (`scripts/parity/make_golden.py`, `tests/fixtures/parity/`, `tests/test_core_parity.py`):
   compiled questions byte-identical including key order (124 action-space/candidate cases),
   gate verdicts (372 random answer sets), encoder states including truncation order (40 cases),
   trace dicts and history lines (39 runs), the order desk along 200 seeds of random actions, and the
   decision wire's request body (byte-identical to upstream's, side by side).
3. **Every import switched.** `cascode/` no longer imports upstream. Tests that used upstream for
   incidental things (the order desk's action declaration, recorded decider, error type) use ours;
   tests whose point is a comparison with upstream's own loop (c0 traces made by upstream's
   controller, step-for-step parity of `s1_only` with upstream's controller, the pin checks) are
   reference tests that skip when upstream is not installed. Without upstream: 230 pass, 9 skip.
4. **Upstream is no longer a runtime dependency.** It is the optional `reference` extra. `httpx`, which
   came through upstream, is now a direct dependency.
5. **Live check after the switch:** local Flash v1.3 through `WireDecider`, order desk seeds 0-9,
   `s1_only`: 10/10, ~1.4 s per decision, and the installed calibration record still binds (same
   config, observer and model hashes).
6. **Renamed:** `ProviderError` → `DeciderError`, `RecordedProvider` → `RecordedDecider`,
   `DecisionProvider` → `WireDecider`, `OpenRouterProvider` → `openrouter_decider`. Some modules still
   import them under the old names (`as ProviderError`); to tidy when next touched.
7. **Lost coverage to restore:** `tests/test_contracts_c0.py` validates c0 against traces made by
   upstream's controller for every termination reason. Without upstream it skips. Port it to
   `PairController` before the `reference` extra goes.
8. **Next:** the departures in §9, each its own change, starting with 1 (parameterless actions in
   System 2's packet) and 2 (keeping the reflex's text out of System 2's state); then the profile
   (§2) moves from `envkit.py` into `core`.

### 2026-12-07: upstream removed (step 4 of §0, done)

The user: "finish removing sys1harness". SystemOneHarness is no longer installed or named in `pyproject.toml`.
1. **c0 coverage restored first** (item 7 above): `tests/test_contracts_c0.py` now builds its traces with our own
   `PairController` over the fixed order desk, one per terminal reason, and validates them against c0. Two of
   upstream's cases have no counterpart and were dropped: `cancelled` (our loop has no cancel) and the
   `ScriptProvider` episode (the one-candidate choice is now reached by the perfect policy). Our handoff is the full
   packet, so the test checks it validates as `HandoffPacket` and that its core keys validate as `HandoffCore`.
2. **Dropped, because their point was upstream itself:** the pin checks and upstream's controller smoke test
   (`test_m0_scaffold.py`), `s1_only` step-for-step against upstream's controller (`test_s1_only.py`), and the wire
   body side by side (`test_core_parity.py`; the explicit body test above it stays).
3. **The golden files stay** in `tests/fixtures/parity/`: frozen upstream outputs, so a departure (§9) still shows
   as a golden change. Their generator, `scripts/parity/make_golden.py`, needed upstream and is removed.
4. `tests/upstream_policy.py` is kept, copied from upstream's tests under Apache-2.0 with its notice.
5. The `[E]` tags in the specs keep their meaning: where a format came from, at `e45a20d`.

### 2026-12-07: environments as plugins

The user asked how this works as a developer framework; the first gap was that adding an environment meant editing
`envkit.py`'s fixed table. Now (`tests/test_envkit_plugins.py`):
1. **Entry-point group `cascode.environments`**: name = environment id, value = a callable returning an `EnvKit`. The
   three built-ins are declared there too, in this project's `pyproject.toml`. `cascode envs` lists them with source.
2. **`envkit.register(id, factory)`** for one process (tests, notebooks).
3. **Ids are unique.** Registering a taken id, or a package declaring a built-in id, is an error, never an override.
   A factory that returns something else, or an `EnvKit` with another `env_id`, is named in the error.
4. **A kit's sealed action map must name the same environment** (checked in `gate_skill`); before, the sealed map's
   id silently became the run's `env_id`.
5. **This is not OpenEnv.** OpenEnv is a protocol for reaching an environment; under plan decision 2 it would be one
   plugin at the edge, registered this way.
6. Found on the way, and right as it is: a skill names its environment in three places (manifest, triggers, eval
   cases), and contract tests 1 and 5 refuse a skill whose copies disagree.

### 2026-12-07: the scaffold and the tutorial

`cascode new-skill` and `docs/tutorial.md`, with `examples/ticket-triage` (its own package, found by entry point)
and `tests/test_tutorial.py`, which runs the tutorial as written. Building them found five places where a plugin
environment did not work, now fixed:
1. **The scaffold** (`cascode/skill/scaffold.py`, moved out of the MCP server, which uses it): for `--env`, actions
   and risks come from the sealed map, triggers name the environment, and eval cases come from the oracle (at least
   4 must-refuse when the seeds hold them, and 3 anti-trigger cases from another environment id).
2. **Step labels** for any environment: `PlanLabeler` over the kit's oracle plan, or the kit's own `labeler`.
   Conservative where the task has more than one right path.
3. **Must-refuse** for any environment: the sealed evaluator reads `solvable()`, or the order desk's
   `hidden().solvable`; neither means solvable on every seed. Such an environment needs `agent_stops=True`.
4. **Offline policies** for any environment: `noisy_plan_policy`. Mistakes are another action, or (half the time)
   the right action with a wrong parameter; without the second kind, a routing task never routes wrong and
   calibration has nothing to measure. Both replay policies now advance their plan only when the environment
   changed (a refused step used to advance it, so the next answer was `finish`). Built-in environments keep the
   old replay so their recorded results stay comparable.
5. **`serve` requests** need only `raw`; `observation` is optional. The skill's observer builds the state from `raw`
   anyway.

The tutorial's result on 200 test tickets (noisy System 1, oracle System 2): uncalibrated alone 164 with 7 wrong
routes run; calibrated alone 100 with none; calibrated pair 190 with none. Calibration needed 4,000 dev episodes;
from 1,000 the held-back bound (3.4%) stays above the 3% target and the gate stays shut.

### 2026-12-07: the system1-skills standard, read both

Plan decision 1, decided by the user (option "read both"). `cascode/skill/standard.py`, `tests/test_standard.py`:
1. **Mapping.** One `next-action` question observer (adapter `observers/next-action.cascode.yaml`, not `.py`, so the
   standard's reference runner defers); one policy per action, its risk in `contract.effects` (`destructive` is
   `irreversible`; reading, `external` is `write` and a policy takes the highest risk of its effects); the rest under
   `x-cascode`: instructions, gate, encoder, parameters, state observer, environments, triggers, evals, pins.
2. **Loader** reads either layout into the same `LoadedSkill`; `calibration_path` and `triggers_path` replace the
   hardcoded `system1/` paths.
3. **Proven:** the order desk, BabyAI and doclabel, converted, run step for step identical to the originals; the
   standard's `conform` reports L0 for each.
4. **Cost:** a converted skill's config hash is `system1.yaml`'s, so its old calibration no longer binds. Recalibrate.
5. `cascode new-skill` writes the standard by default (`--format cascode` for the old); `cascode to-standard`;
   `cascode pin` after a reviewed edit. The MCP server's `new_skill` still writes the old layout.

### 2026-12-07: parameters System 2 writes (`author: s2`)

For τ² retail (tau2-retail.md), where most turns are replies to a customer. A parameter declared `author: s2` (with
`max_chars`) is the one exception to "a System 1 chooses; it does not write": it compiles to a `text` question
(`TextQuestion` in c0) that is kept out of System 1's request (`Compiled.s1_questions`). The gate ignores it. When
System 1 chooses such an action, the controller routes the step to System 2 with handoff reason `s2_writes`; under
`s1_only` the run ends `incomplete/s2_writes`. System 2's text is validated for type and length only: what it says is
preference, not a check (feedback.md §1). `DecisionRequest`'s schema admits the text question type, but the controller
never sends one. Tests: `tests/test_s2_writes.py`.

### 2026-12-07: the old layout removed; the standard is the only one

The user: "drop the old format". The three built-in skills are system1-skills v0 now (converted in place, re-pinned,
frontmatter `system1-spec: v0`). Removed: the `system1/` loader path, `write_manifest`, the converter and
`cascode to-standard`, `--format`. `standard.write` is the one writer (the scaffold and the MCP server's `new_skill`
use it). A folder without `system1.yaml` is not a System 1 skill. The order desk's calibration from the live Flash
run was bound to the old config file; it is kept as a record in `results/calibrations/`. Refit the same day from
`runs/dev-flash13v4-std` (200/200, 715 steps all labelled optimal; Flash served by Substrate's decider through its
gateway): the same shape as before, a `write` threshold only (destructive's 162 labels do not meet its target). Step-for-step equivalence was proven before the removal (commit e94714f).

## 10. The line: the module and its edges (2026-12-07)

The user: keep this "scoped down ... so it can drop into other projects". The module is small; everything else is an
edge or a test bed. `tests/test_core_boundary.py` enforces the line: the core imports no edge.

**The module (core)**
- `core/`: actions, gate, encoder, decider wire, trace.
- `skill/`: the skills standard: load, validate, manifest.
- `calibration/`: fit, record, held-back bound.
- `loop/`: the pair controller, handoff, host policy.
- `sandbox/`: the untrusted observer.
- `contracts/`: c0.
- `s2/`: System 2 clients, with the repair turn.
- `bindings/`: System 1 wires.
- `models.py`: building System 1 and System 2 from a model name.
- `gateway.py`.
- Two ways in: `serve.py` (HTTP) and `mcp_server.py` (MCP).

Install: `pip install cascode` (httpx, pydantic, pyyaml, skills-ref), plus `[serve]` or `[mcp]` for a way in.

**Edges** (import the core, never imported by it):
- `envs/`: environment adapters: BabyAI, doclabel, order desk; OpenEnv when added.
- `evaluator/`: oracles, labellers, the sealed evaluator.
- `backends/`: optional System 1 backends such as the span classifier; extra `[backends]`.
- `experiment/`: the runner, arms and grids.

An edge request format reaches `serve` by name only: `serve.REQUEST_ADAPTERS`, for example
`"span": "cascode.envs.doclabel:request_parts"`.

**Test bed** (not shipped as the module): `scripts/`, `runs/`, the PET and BabyAI studies.

**OpenEnv at the edge only** (plan decision 2, decided 2026-12-07):
- Episodes are to be written in OpenEnv's `EpisodeRecord` fields, so the standard's tools read them (not built yet).
- An OpenEnv adapter goes under `envs/` as an extra when a public OpenEnv environment is used to train or test.
- The core never imports `openenv`.

### Departure (2026-12-07): action preconditions (`requires`)

An action may declare `requires: {name: yes/no question}`. Each compiles to a `noul` question
`<action>__requires__<name>`, asked only when that action is chosen (the lazy binding's prefix rule). The gate counts
it by its probability of *yes* (not max(p, 1-p)), so a likely "no" refuses the step like any weak judgment. First
use: τ²'s writes require the customer's explicit confirmation (plan §2d, beliefs from the customer's words).

### Departure (2026-12-12): scores out of range, and answers that are not the decider's

From the analysis of 2026-12-12 (§4.2.5, 4.2.10), each with a test that fails before it:

- The gate reads every probability and confidence clamped to [0, 1]; NaN, an infinity or text is 0, and a `noul` given
  as NaN is no judgment (0), not a sure "no". Before, 1.7 passed every threshold and a NaN parameter judgment dropped
  out of `min()` (`min(0.95, nan)` is 0.95), so the rest decided alone. A missing answer keeps upstream's reading, so
  the parity golden files are unchanged (`core/util.py` `prob`, `core/gate.py`).
- `Decision.decider_scores`: False for the cache, kNN, Abstain and rule tiers. A calibrated gate's curve was fitted on
  the decision model's scores, so those answers are judged on the host's plain thresholds (`CalibratedGate.plain`); a
  cached answer capped at 0.85 no longer runs a destructive action through a lower fitted threshold. A tier a profile
  writes defaults to True, as if it were a decision model.
