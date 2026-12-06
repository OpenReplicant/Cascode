# The plan (2026-12-06) [P]

Written after a design session with the user. It supersedes the build order in architecture.md section 8
where they differ, and replaces the first draft of architecture.md section 9 written earlier the same day.
Tags as in the other specs: [P] proposal, [U] unverified, [R] research, **[D]** a decision for the user.

## 1. What this project is, among its neighbours

The neighbours in `../` already hold most of the ideas this session arrived at. Their scopes move (the user,
2026-12-06: MetaSoar was the experiment that led here; Morphogen's scope keeps changing), so this plan
depends on each one **only through a contract** (a file format, a record format, a cell), and every claim
about a neighbour says where it was read. Re-read the source before relying on a row.

| Project | The contract this harness uses | Read from [U, read 2026-12-06] |
|---|---|---|
| **system1-skills** (draft v0, moved out of MetaSoar 2026-11-30) | the skill folder and manifest: `SKILL.md` + `system1.yaml`, `observers/`, `scripts/`, `tests/`, `cases/`, `episodes/`; `check`, `test`, `conform` | `../system1-skills/README.md`, `docs/standard.md` sections 1-7 |
| **Morphogen** | **the judge only** (section 5): a cell (`change`, `run`, `better`, `tests`, `in`) in, one verdict and an evidence-log entry out | `../Morphogen/README.md`, `BRIEF.md` (first section); decided by the user 2026-12-06 |
| **MetaSoar** | none at run time; its findings are priors (section 4) and our measurements go back to it | `../MetaSoar/docs/system1-skills.md` (opening, "A cascade, by cost"), `docs/decision-backends.md` |
| **Substrate** | none yet; later the place a proven skill runs live (actuators behind gates `free` / `propose` / `deny`) | `../Substrate/docs/framework.md`, `docs/repos.md` (written 2026-11-24, older than the move above) |
| **Kernel** | none yet; later the Knowledge module of architecture.md | not read; from Substrate's docs |
| **OpenEnv** (the neighbours' environment contract) | the episode record format, if decision 2 says yes | `../MetaSoar/docs/openenv-agreement.md` (a draft marked "not approved") |

Not read at all: Kernel, sysloop, wmk-harness, Morphogen's `PLAN.md`, the standard's sections 8-10, MetaSoar's
`DECISIONS.md` and experiments, and what `../tau2-bench` contains.

**Possible overlap to check before building step 3:** MetaSoar's M-21 designs a runner with "scores
calibrated to precision, a shadow stage, and a lockfile the judge writes". Some of what the table below
calls the harness's contribution may already be designed there or in the standard's later sections. If so,
implement their design rather than ours.

**This harness's place:** the measured, environment-grounded test bed for System 1 skills. It supplies what
the standard says it lacks, each of which the harness already has in some form:

| The standard says (standard.md section 4) | The harness has |
|---|---|
| "Confidence is whatever the observer reports; nothing calibrates it" | `s1pair/calibration/`, fitted on labelled dev runs, bound to the model |
| "No typed reason (no match, tie, low confidence) is given" | the gate's verdict: `run / refused / finish / escalate` with the weakest judgment |
| Effect `risk` is a note; nothing enforces it | risk levels per action, thresholds per risk, host-owned floors |
| "No sandbox" | `s1pair/sandbox` for observers |
| "Nothing records approval or pins files, models or server settings" | manifest hashes and staleness (frozen scope, section 7) |
| L1 shows only the author's own vectors pass | sealed evaluators, oracle labels, held-out seeds, off-the-shelf benchmarks |

So the harness should **not** invent a second skill format. It should run standard skills, add
calibration, typed reasons, risk and sealing around them, and report back what the standard should adopt.

## 2. The idea, stated once

A skill compiles itself from experience. System 2 (Claude) handles what nothing cheaper can; each of its
decisions becomes a case; repeated cases become a policy (a rule, a kNN index, a trained head, a decision
model's question); a judge promotes the policy only on cases it never saw. Over episodes the share of steps
that reach System 2 falls at fixed success. **That curve is the headline result**, not a static comparison
of arms.

**The cascade, cheapest first** (MetaSoar's "cascade by cost", with our gate as its last stage):

1. Constraints: exact cache, rules and scripts with preconditions.
2. Retrieve: nearest past cases (kNN over observer fields or embeddings).
3. Judge: typed questions to a System One model (local Flash v1.3), or a small trained head.
4. Calibrate and gate: one currency across all tiers; thresholds per risk; below them, hand off.
5. System 2: Claude reads `SKILL.md` and decides; the case is recorded.

**System One models' job is the cold start**: with no cases, only they and System 2 can act. As cases
accumulate, cheaper tiers take over the steps they can. Whether a decision model stays worth its cost
once labels exist is an empirical question this harness answers per environment.

## 3. Skills: converge on the system1-skills standard

- `skills/babyai` and `skills/order-desk` use the SystemOneHarness format (`system1/manifest.yaml`,
  `config.yaml`, `triggers.yaml`), which is being phased out anyway. **[D]** Convert them to standard v0
  (`system1.yaml`, `observers/`, `scripts/`, `tests/`, `cases/`) as part of that phase-out, and run them with
  our own core (`s1pair/core/`) as the runner.
- Where the standard has no field for something the harness needs (calibration binding, risk enforcement,
  timing budget, environment profile, staleness pins), put it under an extension key and propose it to the
  standard with the measurement that justifies it.
- **Policies and controllers are the same shape:** a precondition (when it applies), something that acts, a
  termination (when it hands back). A policy picks one action; a controller (an option, in the
  reinforcement-learning sense) runs a sequence: `go_to(red ball)` with a path planner, `jump_gap` holding A
  for k frames. Controllers shrink the decision itself, so they are among the most valuable things to
  compile.
- **Risk is never lowered by composition:** a controller inherits the highest risk of the actions it can
  take. Risk floors belong to the host, not to the skill or its builder.

## 4. What the evidence already says (MetaSoar `docs/decision-backends.md`, 2026-11-25)

From the decision-gates paper (arXiv 2610.00346) and JEVal (arXiv 2610.03935), as MetaSoar read them:

- **When labels exist, a trained classifier wins** (fine-tuned DeBERTa 0.953 vs Jev 0.913 on CLINC-150;
  logistic regression on BGE-small embeddings 0.948). So tiers 1-2 should be expected to beat the decision
  model once cases exist.
- **Raw probabilities are miscalibrated; one temperature per task fixes most of it**, and does not carry
  across option counts. Thresholds belong to one model on one task. That matches our M4 calibration.
- **Cascades pay when the cheap stage knows the task's labels.**
- **The standard's own warning (section 7):** do not assume the fast path is cheaper. Measure cost and time
  per decision for each tier against System 2 alone on the same states.

These are priors to test, not results of ours.

## 5. Two procedures: generate and judge (decided 2026-12-06)

**The user's decision:** if everything is made procedural, two procedures are needed, generate and judge,
and **Morphogen fills the judge role, and only that role**, so the harness cannot fool itself. Any
coding-agent configuration can be slotted in as a builder.

| Role | Who | Holds | Never |
|---|---|---|---|
| **Generate** | this harness's distillation loop; GEPA; a Claude Code worker; any coding-agent configuration; a dispatcher, if one is wanted | the traces, the cases, dev seeds; free to choose what to work on and how | sees held-out seeds, oracle labels on them, or the measure's code |
| **Judge** | Morphogen | the measure, held-out cases, the evidence log | proposes changes, chooses targets, or chooses its own measure |
| **Objective** | a person | what "better" means, through Morphogen's ratchet (a new cheat becomes a test; the judge's fix lands by reviewed change) | delegated to either procedure |

**Why dispatch is on the generate side:** choosing what to optimize and with which measure is where
Goodhart's law gets in. A judge that also chooses targets or measures can drift toward where improvement is
easy to show. A dispatcher is just another generator.

**What fills each role here:**
- **The acting agent** (the dual-process loop) acts in the world and never writes code it then runs. When it
  lacks something (repeated handoffs on one pattern, an `observer_error`, a decision too slow, a goal no
  action reaches) it records a **request**: the need, the capability contract, the traces as evidence.
- **The generator** writes the edge (environment adapter, observer, action space, controllers) and the
  rules (policies, indexes, questions), and fits calibration. **Calibration is generated too**: fitted on dev,
  judged on held-out like everything else. One competent coding agent can write both edge and rules; split
  it across agents only to keep graders apart or when the edge needs other tools (an emulator, a browser).
- **The harness gives the judge exactly two things:** a way to run episodes (the cell's `run`) and the sealed
  score (`better`). Each generated artifact is a cell: `change` = its files; `better` = System 2 call rate or
  cost at no loss of success; `tests` = contract tests, the skill's vectors, held-out success; `in` = the skill.
- **Benchmark-shaped environments (section 6) keep the measure external by construction:** BALROG, Mario and
  tau2-bench bring graders neither procedure wrote.
- **GEPA becomes one generator among others.** The distillation loop is already close to it (proposals from
  reflection on traces); GEPA's own loop selects on a validation set it holds, which is its Goodhart risk.
  Behind Morphogen that risk goes, and "GEPA" no longer needs to be a frozen item on its own.

**Held-out data wears out.** Each verdict leaks a little about the held-out set, so after many verdicts the
generator has in effect fitted it. The judge needs a budget of verdicts per held-out set, or fresh held-out
seeds over time (cheap here: BabyAI and Mario seeds are free). Paired rounds and a sign test handle noise,
not this. [P: propose to Morphogen if it has no such budget; check its docs first.]

**The artifacts form a build graph:** environment adapter -> observer -> state encoder -> tiers ->
calibration -> gate. Each records the hashes of what it was fitted against; a change upstream makes the
rest stale and it goes back to the judge. (This is "manifest staleness", now on the critical path.)

## 6. Environments: a pluggable layer, aligned with benchmarks

"The harness edge" is mostly the environment. Make it pluggable, but **only along the shapes that
off-the-shelf benchmarks already have**, so every environment arrives with its own grader.

**The contract** (what `s1pair/envs/` already roughly is): `reset(seed)`, `observe() -> Observation`,
`step(action) -> Result`, a sealed `score()`, an **episode profile** (workflow, game or realtime; what ends
an episode; whether refusing is ever right), and optionally `snapshot()` / `restore()` for oracles.

**Adapter families, in order of use:**

| Family | Benchmarks | Oracle | Why |
|---|---|---|---|
| Gymnasium, text-rendered | BALROG: BabyAI (now), TextWorld, Crafter, BabaIsAI, MiniHack, NetHack | search over `deepcopy` or snapshots | discrete actions, leaderboards to compare with |
| Gymnasium, emulator | Mario (gym-super-mario-bros, nes-py) | search over nes-py snapshots | "mostly easy, sometimes hard"; no ceiling (Orak: frontier models 30-40% of the distance) |
| Tool-calling, simulated user | tau2-bench (in `../`) | its own task checks | the order desk's shape on a public benchmark: refusals, policy, irreversible actions |
| Browser | BrowserGym / WebArena-style | task success | open action spaces, propose-then-select (later rung) |
| OpenEnv | Substrate's and MetaSoar's environments | per environment | interop with the neighbours (below) |

**OpenEnv [D].** It was dropped on 2026-12-02 because its value is environment catalogues for RL on LLMs.
Two things changed: the neighbours standardised on it (Substrate's framework, MetaSoar's agreement draft
pinning `openenv==0.15.0`), and the system1-skills standard records episodes in OpenEnv's `EpisodeRecord`
format. Proposal: **write our episodes in that record format** (the standard says a harness without OpenEnv
may write the same fields), and add an OpenEnv adapter only when we want to run a Substrate or MetaSoar
environment. That keeps the 2026-12-02 decision's intent (no OpenEnv runtime in the core) while meeting the
neighbours at the edge.

**The oracle label rule needs care per family.** In BabyAI the oracle sees the whole grid while the agent
sees a 7x7 window, so a reasonable exploring step can be labelled wrong. Measure how often on the 50 test
seeds before trusting BabyAI calibration, or label against what the agent could see. [U]

## 7. Build order

Each step ends in a measurement; later steps may change with what earlier ones show.

1. **Finish M9 on BabyAI** with the current skill: local Flash v1.3 alone, Haiku alone, the pairs; BALROG as
   reference. Measure the label rule's partial-observability error rate. `s1pair watch` with the actor per step.
2. **Tier field in the trace and two cheap tiers:** an exact cache and a kNN, each a `Decider`, fed by System
   2's decisions on dev seeds only. Plot System 2 call rate and success over episodes. This is the first
   version of the headline curve.
3. **Convert `skills/babyai` to system1-skills v0** [D] and run it through `s1pair/core` as the runner, with
   calibration, typed reasons and risk around it. Pass `python -m system1 check` and `conform`.
4. **Requests and the builder, one loop by hand:** the agent's requests are written to a file; Claude Code
   writes a `policy.py` or a controller (`go_to`) from them; Morphogen judges it as a cell on dev seeds;
   promoted only on held-out. Record what had to be done by hand.
5. **Episodes in OpenEnv's record format** [D], so `python -m system1 episodes` accepts our runs.
6. **Mario** as the second environment: adapter with `SIMPLE_MOVEMENT` and actions held for k frames, a text
   observation from RAM (as Orak does) or frames if the Flash GGUF serves images [U], the oracle by search
   over snapshots, a `jump_gap` controller as the first compiled one. The ROM ships bundled with the
   package; licensing is the user's call [D].
7. **tau2-bench** as the public replacement for the order desk, then TextWorld; then the write-up the user
   wants once two environments can be compared.

## 7a. Deferred, not dropped

From architecture.md section 8, not in this build order, still wanted: the turn-taking toy and the speech
port (section 5 there), the knowledge module (BabyAI spatial memory; the user's graph agent / Kernel), and
"the order desk by voice" as the composition test. They return after step 7, or earlier if the user says so.

## 7b. What this is heading toward (the user, 2026-12-06)

Three outputs, each with its own home:

| Output | Home | Content |
|---|---|---|
| **A paper** | this repository's write-up | skills that compile themselves behind a judge they cannot edit; System 2 call rate over episodes at fixed success on public benchmarks (BabyAI, Mario, tau2-bench); which tiers take over, and where System One models earn their place |
| **A standard** | `../system1-skills` | what the measurements justify adding: calibration binding, typed handoff reasons, enforced risk, staleness pins, the environment profile, the judge contract |
| **An implementation** | this repository (`s1pair/`), with Morphogen as the judge | the runner, the cascade, the gate, the environment layer, the generate loop |

The paper needs the second environment (step 6) before it is written; the standard proposals need the
measurement behind each one.

## 8. Decisions for the user

1. Convert our skills to the system1-skills standard (section 3)? Recommended: yes, during the
   SystemOneHarness phase-out.
2. Write episodes in OpenEnv's record format and keep an OpenEnv adapter as optional (section 6)?
   Recommended: yes; it revisits the 2026-12-02 decision only at the edge.
3. Unfreeze manifest staleness now, since the build graph depends on it? Recommended: yes, in its smallest
   form (hashes recorded, stale flagged, nothing automatic).
4. Mario's bundled ROM.
5. Where proposals to the standard go: the system1-skills repository directly, or through MetaSoar's
   decision log.

Decided 2026-12-06: Morphogen is the judge only; generate and judge are separate procedures; the objective
is a person's (section 5).

Still frozen: c0 duplication, trigger layer 3, the ladder. GEPA as a frozen item is replaced by section 5: it
is one generator behind the judge, used when wanted.
