# System 1 skills and a dual-process harness: design specs

> **History (2026-12-21).** All of this describes the Python version, at the tag `archive/python-1`; its install steps and
> commands do not work here. Only [skill-standard.md](skill-standard.md) is current, with [terms.md](terms.md), a draft
> for its next version. What runs now is in the [README](../README.md).
>
> Status (2026-12-07): this is the original design, amended in each file's Changes. Much of it is history:
> SystemOneHarness is removed (the harness's contracts are `modules.md` and `cascode/core/`), and skills use the
> system1-skills v0 layout (`SKILL.md` + `system1.yaml`), not the `system1/` folder described below. What is
> current: **[plan.md](plan.md) (start with §0, scope)**, [modules.md](modules.md), [feedback.md](feedback.md),
> [architecture.md](architecture.md). `[E]` still marks a format's origin.

Two separate projects that share four contracts.

| | Project A: System 1 skill format | Project B: dual-process harness |
|---|---|---|
| What | An extension of the Agent Skills standard: an ordinary skill (SKILL.md) plus an optional `system1/` folder that says what a **reflex** is | An LLM (System 2) paired with a fast decision loop (System 1), built on SystemOneHarness; environments as workspaces (OpenEnv dropped 2026-12-02) |
| Decides | the format of reflex assets: config, observer, triggers, evals, calibration, ledger, model card | **when** a reflex runs, **how far** to trust it, **how** it improves |
| Spec | [skill-spec.md](skill-spec.md), **draft v0, provisional** | [harness-spec.md](harness-spec.md) |
| Methods | [methodology.md](methodology.md): how to work with decision models (framing, options, questions, situations, calibration), and what the harness adds | |
| Built | after the harness has run 2-3 skills (v0.1) | first |

**The boundary** is [contracts.md](contracts.md): Observation, Decision, Handoff, Trace (plus the
Calibration and Ledger record formats). It is the only place those schemas are defined. A skill
never depends on harness internals; the harness reads a skill only through the skill format and
those contracts.

## Status legend (used in every file)

- **[E]** exists in SystemOneHarness at commit `e45a20d` (github.com/HarnessRouter/SystemOneHarness,
  Apache 2.0), verified by reading the code. Where its docs and code disagree, the code is followed
  and the disagreement is listed (harness-spec §2).
- **[P]** proposed. These are ideas discussed with the user, not settled decisions. Each file ends
  with open questions.
- **[U]** unverified external fact; check before relying on it.
- **[W]** checked on the web on 2026-12-02 (Agent Skills spec and `skills-ref` validator, OpenEnv
  docs, GEPA docs).

## Reading order

1. This file.
2. [contracts.md](contracts.md): the shared objects; read §0 and the "Existing" subsections first.
3. [harness-spec.md](harness-spec.md): §2 (what exists), §3 (architecture), §11 (milestones).
4. [skill-spec.md](skill-spec.md): §3-§5 for the files the first milestone creates.
5. The rest of harness-spec as each milestone needs it.

## Prerequisites

- Python ≥ 3.10.
- SystemOneHarness at `e45a20d` installed as a dependency:
  `pip install "systemone-harness @ git+https://github.com/HarnessRouter/SystemOneHarness@e45a20d"`.
  Its own tests use `RecordedProvider`/`ScriptProvider` and need no key.
- Live model runs only: `OPENROUTER_API_KEY` or `TYPESAFE_API_KEY` (Jev; upstream
  `provider_from_env` reads them in that order). System 2 live runs also use `OPENROUTER_API_KEY`
  [U endpoint/model]. Tests never need a key.
- Later milestones: GEPA (`gepa` [U version]), Agent
  Skills validator (`skills-ref`).

## First milestone (harness-spec M0 + M1)

A vertical slice on the order desk, with no external service:

1. Package scaffold depending on SystemOneHarness `e45a20d`; offline tests with sockets blocked.
2. Contracts c0 as pydantic models; an unmodified upstream trace validates.
3. `SeededOrderDesk(seed)`: the upstream order desk with seeded scenarios, including must-refuse
   families; hidden `goal_met`.
4. The order-desk skill: `SKILL.md`, `system1/manifest.yaml`, `system1/config.yaml`,
   `system1/observer.py`, `system1/triggers.yaml`, `system1/evals/cases.jsonl` (20 cases, ≥ 4
   must-refuse, ≥ 3 anti-trigger). Passes `skills-ref validate`.
5. Loader with staleness check; sealed evaluator writing outcomes outside the decision path;
   `s1_only` arm over seeds 0-99 with recorded providers.

Acceptance criteria: harness-spec §11, M0 and M1.

## Suggested opening prompt for the coding session

> Read README.md, contracts.md, harness-spec.md and skill-spec.md in this directory. They are the
> design; items tagged [P] are proposals and [U] are unverified, so flag anything that turns out
> wrong instead of working around it silently. Build milestones M0 and M1 from harness-spec §11
> only. Use SystemOneHarness pinned at commit e45a20d as a dependency (do not fork or edit it);
> reuse its ActionSpace, StateEncoder, Gate, providers, Environment types and OrderWorkflow. All
> tests must run offline with RecordedProvider/ScriptProvider and no API keys. Reward, goal_met,
> labels and eval expectations must never reach a decision state. Start by writing the c0 contract
> models and the test that an upstream Run.to_dict() validates against them, then SeededOrderDesk
> with its oracle, then the order-desk skill and loader, then the s1_only runner. Stop after M1's
> acceptance criteria pass and report: what passed, what you changed in the specs and why, and the
> open questions you hit.

## Files

| File | Contents |
|---|---|
| [README.md](README.md) | this overview |
| [contracts.md](contracts.md) | Observation, Decision, Handoff, Trace, Calibration, Ledger schemas; existing vs added fields |
| [harness-spec.md](harness-spec.md) | Project B: what exists, architecture, trust, handoff, environments, safety boundary, improvement loop, ladder, experiment, milestones, non-goals |
| [skill-standard.md](skill-standard.md) | the skill standard v0.1, which the Elixir line loads; it replaces the draft below |
| [skill-spec.md](skill-spec.md) | Project A: draft v0 of the skill format and the definition of a reflex |
| [plan.md](plan.md) | the current plan: scope (§0), neighbours, the cascade, feedback, build order, open decisions |
| [modules.md](modules.md) | the module contracts of `cascode/core/` |
| [glossary.md](glossary.md) | the harness in standard RL terms (use these) |
| [feedback.md](feedback.md) | graders, empirical vs preference reward, the adversary (Morphogen) |
| [architecture.md](architecture.md) | the big picture and the environment declaration |
| [methodology.md](methodology.md), [prior-art.md](prior-art.md), [doclabel-format.md](doclabel-format.md) | methods, related work, the doclabel format |
| [research-world-modeler.md](research-world-modeler.md) | Research direction [R], not core: a recursive graph world model with ontologies and catalogs, as a System 1 provider, memory and workspace |
