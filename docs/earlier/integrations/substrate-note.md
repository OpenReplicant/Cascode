# What Substrate would need from the harness (note, 2026-12-06; not built)

This was asked by mapkit, for the owner's aim: the harness, Morphogen and mapkit integrated into Substrate. Substrate
takes contracts, not code (its README: Backstage files, MCP, OpenEnv, Morphogen's cells, an OpenAI- or
Anthropic-compatible endpoint). So the harness should reach Substrate as a **service with a stable wire, plus files**.

## What is stable today, and what is not

- **Stable enough to depend on:**
  - the `/v1/systemone` decision wire;
  - the c0 contracts (`schemas/c0/*.json`: Observation, HandoffPacket, responses, Run/Step, Outcome, StepLabel,
    Calibration);
  - `calibration.json`;
  - the labelled-decision and doclabel file formats (`s1-specs/doclabel-format.md`).
- **Not stable:**
  - the Python API (`cascode.core`, `cascode.loop`; module contracts in `s1-specs/modules.md`, mid-rewrite);
  - the skill format: now the system1-skills v0 layout (decided and done 2026-12-07), with harness extras under
    `x-cascode` that may still move as the standard adopts them.

## The service Substrate would call: one decision, calibrated

`POST /v1/s1/decide`
- **Request:** `{skill, goal, raw}`. `raw` is the environment's observation as the skill's observer reads it. Optional:
  `history`, `episode_id`.
- **Response:**
  - `action` and `params`, from the compiled action space;
  - `verdict`: `run`, `refused` or `escalate`;
  - `risk`;
  - `score`, the calibrated value;
  - `threshold`;
  - `reason`, typed as in the handoff reasons;
  - `calibration_id` and `bound_to`, so the caller knows which fit decided;
  - if refused or escalated, a c0 `HandoffPacket` ready for System 2.

The harness decides and never acts: Substrate's actuator queue executes. Risk maps onto Substrate's gates:

| Risk | Gate |
|---|---|
| `read` | `free` |
| `write` | `propose`, unless the calibrated verdict is `run` at the write threshold |
| `destructive` | always `propose` |

`POST /v1/s1/outcome {episode_id, step, label, label_source}` reports what was learned afterwards: an approval, a
correction, an oracle. It is written as a labelled-decision record, the input to the next fit.

## System 2

Either Substrate's channel delivers the `HandoffPacket` to a live Claude Code session and posts the reply back
(`POST /v1/s1/handoff/{id}`), or the harness calls System 2 itself. Either way, **every model call goes through
Substrate's gateway**:
- the decision model behind bifrost (Morphogen's advice, 2026-12-06);
- Claude through bifrost's `/anthropic_passthrough`, which Substrate found forwards a Claude login (S-144/145).

That also gives Morphogen its `metered.*` System 2 count, using Substrate's existing meter (S-193).

## Files Substrate would hold

- **Skills folders** (the standard, once converted), with their `calibration.json`, cases and backend descriptors
  (plan §2c).
- **Decisions and labels into the kernel,** with provenance, as labelled-decision records.
- **The harness's Morphogen cells** in its `catalog-info.yaml`, judged from the trunk in Podman.

## Environments

A Substrate environment (signals in, actuator queues out) fits the harness's `Environment` contract: `observe` is the
latest signal, `execute` enqueues behind the gate. The episode profile (agent may stop, repeat rule, time budget for
real-time signals) is declared host-side by Substrate, not by a skill.

## Missing before it can be built

1. **The service itself.** The decision loop exists as a library and a CLI, not as an HTTP service.
2. **Skill conversion to the standard** (owner decision).
3. **A System 1 backend admitted per regime** (plan §2b). Today Flash is admitted on the order desk and disqualified
   on BabyAI. PET is being measured now.
4. **The Python API frozen** behind the service, or kept internal.


## Run monitoring and controls (proposal, 2026-12-07; architecture.md §11)

For Substrate as MAPE-K manager over the harness. The harness is the managed element and does its own Monitor; Analyze,
Plan and Execute are Substrate's, judging is Morphogen's.

**Out: alerts as events.** One JSON object per alert, today a line in `<run>/monitor.jsonl`:

```json
{"kind": "systematic", "run_id": "pair_step-tau2-retail-01003", "detail": "all 3 episodes so far ended incomplete/handoff_budget", "stop": true}
```

Kinds today: `systematic` (stops a live run), `provider_error`, `s2_invalid`, `repeated_call`, `near_token_limit`.
Proposed additions: the run directory, the harness and skill versions (commit, pins), and a timestamp, so an event
names exactly what was running.

**In: controls** (not built; MCP tools or HTTP on `cascode serve`):
- `run_status(run)`: episodes done, reasons so far, alerts;
- `stop_run(run)`: stop after the episodes in flight;
- `rerun(run, seeds, version)`: the same seeds on a given harness commit and skill pin;
- `compare(current, candidate, seeds)`: both versions on the same seeds, the evidence Morphogen judges.

**Two kinds of edit, and what each costs** (architecture.md §11): a *harness edit* (code) is judged by rerunning
the same seeds, old against new, in minutes; a *skill edit* (config, observer, instructions) invalidates the skill's
calibration, so it needs a live dev refit and a held-out test before it is promoted. Substrate should tag every
proposed fix with its kind before planning it. An edit touching both counts as a skill edit.
