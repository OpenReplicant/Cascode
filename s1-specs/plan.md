# The plan (2026-12-06) [P]

Written after a design session with the user. It supersedes the build order in architecture.md section 8
where they differ, and replaces the first draft of architecture.md section 9 written earlier the same day.
Tags as in the other specs: [P] proposal, [U] unverified, [R] research, **[D]** a decision for the user.

## 0. Scope (the user, 2026-12-07) [P]

This is an old field (reinforcement learning, cascades and learning to defer, selective prediction, dual-process
theory, skill compilation; prior-art.md) done in a new way: with language models as System 2 and decision models as
System 1. Nothing below is out of scope, but most of it is research to visit later, not work for the paper.

**The claim the paper makes:** a skill compiles itself behind a judge it cannot edit. Its System 1 acts only where a
calibrated, per-risk gate allows, and the share of steps that reach System 2 falls over episodes at fixed success, on
public benchmarks. The grader it is calibrated against is declared and bound (feedback.md).

| Tier | What | Where |
|---|---|---|
| **Core: the paper needs it** | runner, gate, calibration, sealing (done); the standard layout (done); a second public environment; the first cheap tiers (exact cache, kNN) for the headline curve; graders bound to calibrations | §7 steps 2 and 7, feedback.md §4.1 |
| **Next: after the paper's runs** | `cascode distill` (an existing `SKILL.md` to a System 1 skill); counterfactual replay as a labeller; the adversary contract for Morphogen; the cost model and the front | feedback.md §4.2-4.3, §2d steps 1-2 |
| **Research, parked** | situations (§2a), searching over backends (§2c), RL backends, MORL and embedding progress (§2d beyond steps 1-2), System 2 artifacts (§2e), graph reasoning, the world modeler, voice and turn-taking (§7a), TextWorld, the browser task | each section keeps its notes; none is built until a core result asks for it |

**The second environment, decided 2026-12-07 (the user):** τ² retail first, with a NIM model (design:
[tau2-retail.md](tau2-retail.md)). Then Mario, with a different purpose: to prove that System 2 can change the
environment's observers and controllers (choose vision components or any other tool), not only decide steps. Mario also tests
whether feedback and reward can be manipulated, and who may change what (feedback.md §3a). The user will supply
the ROM.

**Terms:** standard RL and ML terms throughout ([glossary.md](glossary.md)); the parked research are other policy
classes and learners in the same framework, to complement or compete with the ladder.

A new idea goes into the Research row with a line saying which core result would make it worth building.

## 1. What this project is, among its neighbours

The neighbours in `../` already hold most of the ideas this session arrived at. Their scopes move (the user,
2026-12-06: MetaSoar was the experiment that led here; Morphogen's scope keeps changing), so this plan
depends on each one **only through a contract** (a file format, a record format, a cell), and every claim
about a neighbour says where it was read. Re-read the source before relying on a row.

| Project | The contract this harness uses | Read from [U, read 2026-12-06] |
|---|---|---|
| **system1-skills** (draft v0, moved out of MetaSoar 2026-11-30) | the skill folder and manifest: `SKILL.md` + `system1.yaml`, `observers/`, `scripts/`, `tests/`, `cases/`, `episodes/`; `check`, `test`, `conform` | `../system1-skills/README.md`, `docs/standard.md` sections 1-7 |
| **Morphogen** | **the judge plus practice scoring** (Substrate S-242, 2026-12-12; was "MAPE-K around a cell", 2026-12-08, and "the judge only", section 5): a cell (`change`, `run`, `better`, `tests`, `in`) in, one verdict and an evidence-log entry out | `../Morphogen/README.md`, `BRIEF.md` (first section); decided by the user 2026-12-06. *Current direction, 2026-12-17 (Substrate S-308):* two halves, a judge in a forge's CI and a keeper (a watcher on this loop with an Elixir orchestrator) that deploys what the judge signed; it reads the map, catalogs and blueprints as `morphogen-spec` files and writes no code |
| **MetaSoar** | none at run time; its findings are priors (section 4) and our measurements go back to it | `../MetaSoar/docs/system1-skills.md` (opening, "A cascade, by cost"), `docs/decision-backends.md` |
| **Substrate** | pins this harness and runs its service and MCP server; home of the manager, the agent the person talks to (S-239, 2026-12-12; not built) | `../Substrate/README.md`, `DECISIONS.md` |
| **graphboard**, formerly mapkit (renamed 2026-12-07; the map and memory, loaded as skills and tools by Substrate's manager; until the manager exists, `scripts/start.sh` in Substrate starts graphboard's agent) | none yet; candidates below (section 5b) | `../graphboard/README.md`, `HANDOFF.md` (read 2026-12-06, as mapkit) |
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
| "Confidence is whatever the observer reports; nothing calibrates it" | `cascode/calibration/`, fitted on labelled dev runs, bound to the model |
| "No typed reason (no match, tie, low confidence) is given" | the gate's verdict: `run / refused / finish / escalate` with the weakest judgment |
| Effect `risk` is a note; nothing enforces it | risk levels per action, thresholds per risk, host-owned floors |
| "No sandbox" | `cascode/sandbox` for observers |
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

## 2a. Hypothesis: situations remove the calibration middle man (the user, 2026-12-06) [P]

**The question that led here:** does calibration turn into its own classification problem? A global curve
from raw score to P(right) ignores the input, but System 1's errors cluster by situation (Flash may be
calibrated when the goal is in view and overconfident when it is not). Conditioning on the input makes it a
classifier: P(System 1 is right | state, score), which needs labels, held-out data and calibration of its own.

**The proposal:** make the **situation** the unit of a skill. A situation is a recognised kind of state that
carries its policy and its record. Confidence then factors into

- **P(the situation is recognised correctly):** 1 for a rule on observer fields (nothing to calibrate);
  calibrated only for fuzzy recognisers (kNN, or a decision model asked "which situation is this?", a
  narrower and more stable question than "which action?");
- **P(the policy is right | the situation):** a count from cases (e.g. 47 of 50) with a Wilson lower bound
  against the risk threshold. No curve, no model.

This is group-conditional (Mondrian) calibration with the groups set to the skill's own trigger vocabulary,
and it fills the standard's "nothing calibrates it" gap with counts rather than a new component. **The
decision model's role shifts toward recognising situations rather than choosing actions.**

**Case graph.** Sparse situations need to back off to a parent ("door of unknown colour" -> "door"), which
needs a typed hierarchy; matching a state to a stored case is mapkit's same-or-new question; transitions
between cases are a world model. mapkit already has each piece (section 5b).

**Packaged form.** A skill ships a situation ontology, recognisers, a policy and a reliability table per
situation (pinned to observer and policy hashes), and optionally its case graph. Where recognition is
rule-based the table is model-independent, so the skill moves between hosts without recalibration; fuzzy
recognisers stay bound to their model. **The shipped counts are the author's claims:** a host checks them on
its own traffic in shadow mode and promotes through the judge (section 5), never on the author's word.

**The test (BabyAI dev labels, step 1b):** a few rule-based situations from observer fields (goal in view or
not, object in front, carrying, subtask), then compare on held-out seeds: (a) one global calibration of
Flash's raw score; (b) per-situation thresholds on that score; (c) per-situation policies with counted
reliability and no decision model where rules recognise the situation. Report coverage (steps System 1 takes)
at a fixed error rate, and whether calibration error differs by situation. The "goal not in view" group also
measures the label rule's partial-observability problem (section 6).

### When to compile, and the other two modes (the user, 2026-12-07) [P]

Rule of thumb: **System 2 is prompted to write a rule, a cache entry or a question for System 1 when it has succeeded
repeatedly in the same situation.** In RL terms this is the trigger for distillation (glossary.md). Per situation
(the state abstraction above), from the episodes System 2 handled:

| Mode | Evidence | Response |
|---|---|---|
| **Compile** | grader-confirmed successes whose lower confidence bound clears the target for the action's risk, *and* System 2 chose consistently | System 2 writes the cheaper tier (cache entry, rule, a question for the decision model); judged on held-out cases (§5) before it is promoted |
| **Split** | successes, but System 2's choices differ, or mixed success | the situation is too coarse: System 2 writes a question that separates it; then each part is counted on its own |
| **Diagnose** | repeated failure | compile nothing. Either the view hides what the decision needs (fix the observer), System 2 lacks knowledge (fix the skill), or the case is outside the skill or its objective (a person). System 2 may propose the diagnosis; changes to the objective or the grader stay a person's (feedback.md §3a) |

- "Succeeded" is the grader's verdict, never System 2's claim (generate and judge are separate, §5).
- The count is not a fixed k: the same bound the gate uses, so a read compiles on fewer cases than an
  irreversible action.
- First data: τ² retail (tau2-retail.md), whose situations repeat (authenticate, look up, confirm before a write)
  and whose grader is τ²'s own.

## 2b. Every backend earns its slot, and can be disqualified (the user, 2026-12-06)

**The case that prompted this.** Flash v1.3 is pre-trained and frozen. On BabyAI it won 12/200 dev episodes, 74%
of its moves were wrong, and its confidence ranked right moves below wrong ones (AUROC 0.41 on 2,574 labelled steps;
harness-spec M9 step 3 item 13). Nothing
at run time changes that, because it does not learn there. The calibration fit then disqualified it: no cut-off
reaches the target error, held-back or in-sample, so it covers 0% of the steps. That is the procedure working, and it
should be the same for every backend, not a special finding about one model.

**Admission test, the same for any backend** in the System 1 slot (rule, kNN, decision model, learned policy):
- Fit on dev seeds. Report coverage at the target error per risk, with the bound held back (section 2a's per-situation
  version included).
- **Disqualified:** coverage 0 at every risk, or calibration that ranks no better than chance (AUROC of its score
  against the labels about 0.5 or below). It stays in the catalog with its verdict and evidence, so it is not retried
  blindly.
- Admission and promotion go through the judge (section 5) on held-out seeds, never on the dev fit's word.
- **Floors** reported beside every backend:
  - **uniform random** over the feasible actions: the success floor, which earns no coverage, since it has no
    confidence;
  - **System 2 alone**: the ceiling, at its call cost.

**Candidates for games, where a frozen decision model fails** (generate side; each one is only a candidate until the
judge says so):
1. **Imitation from System 2 traces.** Learn only from System 2 runs on dev or train seeds, never the test split
   (Haiku's 47/50 was on test). Observer fields map to an action through kNN or a small classifier. This is the skill compiling itself (§2).
2. **Distillation from the privileged oracle.** The BFS oracle sees the whole grid. A policy trained on its labels sees
   only the observation ("learning by cheating"). This is allowed only in training, on train seeds; the deployed
   policy's state stays the observation.
3. **Reinforcement learning** (for example PPO on the observer's fields, with random exploration). BabyAI's
   one-room subtasks are classic RL tasks, cheap on the shared GPU. Reward is a *training* signal on train seeds only.
   The run-time rule stands: reward never reaches a decision state. The policy's action probability is the score to
   calibrate, like any other backend's.
4. **Contextual bandits with exploration over the cascade's options.** Mainly for the order desk and doclabel, where
   an episode is one decision.
5. **Fine-tuning the decision model** (LoRA on Flash, with System 2 or oracle labels). It "cannot learn" only at run
   time. This is the heaviest option and the last one to try.
6. **Rules over a map the agent builds from what it has seen** (a planner on observed cells only, never the hidden
   grid).
7. **Variable-order Markov models: context trees, or prediction suffix trees, over recent (observation, action)
   history.**
   - Learned from the same traces as item 1. Each node is a situation with counts, so its reliability is counted,
     not calibrated: §2a's idea in its purest form.
   - The history depth handles partial observability. The observation alone is not Markov in BabyAI, and that is
     where Flash loops.
   - Monte Carlo tree search over a Markov decision process is a different candidate. It needs a model of the
     environment: one learned from observations is allowed, the hidden simulator never. And it is slow, so it belongs
     nearer System 2 than System 1.

The slot's contract for any of these: input is the observer's state only; output is a choice per question with a score;
the score must survive the admission test; one decision must fit the profile's time budget.

Catalog: these are entries in MetaSoar's `catalog/` (`learning`, `decision-models`, `choosing`), with `basis` and
`state`. A verdict here updates `basis: measured-here` there through a contract, without editing that repository
(§1).

### More architectures, the baselines for τ², and the objectives (the user, 2026-12-07) [P]

The harness's contribution (gate, calibration, certificates, generate and judge apart) does not depend on what System 1
is. Architectures not yet tried, beside the candidates above:

| Architecture | Strength | Weakness |
|---|---|---|
| A small general LLM scored by token probabilities | any open model, no special wire | probabilities need calibration; slower |
| **The same vendor's cheaper model** (Haiku under a larger model; no-thinking under thinking) | no new stack; the industry's obvious baseline | API cost; no token probabilities, so its confidence is its own claim |
| A small model distilled from System 2's decisions | the standard distillation route | training runs and data |
| Exact cache, nearest neighbours over System 2's decisions | nearly free, transparent | covers only what it has seen |
| **Proposing and verifying** (System 1 proposes, System 2 only checks: audit mode as a tier) | checking is cheaper than generating, as in speculative decoding | still a System 2 call |
| **Conformal action sets** (System 1 returns a short set with a coverage guarantee; System 2 picks within it) | narrows System 2's work, with a guarantee | needs exchangeable calibration data |
| **Deterministic policy checks as a guard** (e.g. τ²: only pending orders cancel; identity before any write) | catches violations whatever decides | covers only what can be stated |
| **A narrow policy on frozen pretrained features** (classic RL or a small head, e.g. PPO or a linear probe over an LLM's or decision model's embedding of the state), trusted only inside its calibrated region | cheap, fast, precise where it has been shown to work | overfits and fails silently outside it (Procgen): usable only behind the gate, novelty and surprise |

Why the last row matters (the user, 2026-12-07): traditional RL policies are narrow and overfit, which is part of why the
field moved to large pretrained models; but a pretrained decision model, or an LLM, cannot be trusted outside what it
knows well either. The harness does not need any component to generalise: generality comes from System 2,
efficiency from narrow parts, and safety from knowing which one applies (calibration per situation, novelty,
surprise). A narrow policy is then a legitimate leaf of the cascade, compiled only where the §2a rule says the
situation is stable and well covered.

**Baselines for τ² retail** (each run on the same train and test tasks):
1. NIM alone (System 2 ceiling at its cost), with and without prompt caching of the policy prefix.
2. A small free NIM model as System 1 under the large one (the same-family baseline; the user, 2026-12-07: tests
   that called for Haiku use a free NIM model instead). Candidates in the NIM catalog (listed 2026-12-07):
   `nvidia/nemotron-3.5-lightning-30b-a3b`, `nvidia/nemotron-3.5-bolt-e4b`, `google/gemma-3-12b-it`.
3. Nearest neighbours over NIM's train-split decisions as System 1.
4. Flash as System 1 (the decision-model arm).
5. Later: a model distilled from System 2's train decisions.
6. Classic RL as the reference on BabyAI rather than τ² (74 text tasks are too few to learn from scratch): PPO, the
   agent BabyAI was built for, with its sample count beside a skill compiled from a few System 2 demonstrations.

**Objectives (KPIs), reported together, never one alone** (§2d, MORL):
- success (τ² reward > 0), with pass^k over trials;
- wrong writes executed, weighted by risk (irreversible ones count most);
- System 2 calls per episode, and **System 2 cost with prompt caching**: each τ² call resends about 16k tokens of
  policy, which a cache prices at about a tenth. Savings claimed against an uncached System 2 are inflated;
- latency per decision and per episode;
- the person's load (holds and handovers).

A backend wins a regime only on the front of these, never on one number.

## 2c. Searching over backends, like AutoML, and skills as the map of regimes (the user, 2026-12-06) [P]

**The idea.** Do not hand-pick a System 1 backend. Search a catalog of them per skill, the way AutoML searches models
and settings. The skills standard lets any backend ship in a skill folder, so an agent's collection of skills becomes
its map of the regimes it can handle: which kind of situation, and which backend is admitted there.

**The search space already exists.** MetaSoar's `catalog/` (read 2026-12-06):
- **46 options** fill the `decision-backend` role. Several are `built` and `measured-here` (counting-rules,
  decision-tree, nearest-cases, logistic-regression, tabicl). Each has `learns-from`, `strong-when`, `fails-when` and
  `cost`.
- A **`method-chooser` role** (track-record-chooser, contextual-bandit-chooser, combinators): that is the AutoML chooser.
- **Missing, as far as a search showed:** context trees (§2b item 7), policy RL such as PPO (only Soar-RL appears, as an
  escalation gate), and imitation policies. Additions go through MetaSoar's own process (§1), not from here.

**Who does what** (§5, generate and judge):
- **The chooser searches.** That is the generate side: it may use the catalog's priors and past verdicts.
- **The admission test (§2b) is the objective's measurement, and Morphogen gives the verdict.** The chooser never
  grades its own pick.
- **What the harness adds to the catalog is evidence.** A verdict per (backend, environment profile) turns
  `general-knowledge-unchecked` into `measured-here`.
- **The verdict table is the meta-dataset.** The environment profile is its meta-features: kind, observability,
  episode length, number of actions, which labels exist (oracle, System 2, none), and the decision time budget. Rows
  = regimes, columns = backends. That table ranks what to try first in a new regime: AutoML's warm start, here learned
  from our own verdicts.

**Skills as the map of regimes: three levels, each one a classifier.**
1. **Skill** (its triggers: is this my kind of task?).
2. **Situation** inside the skill (§2a).
3. **Backend admitted for that situation** (§2b), with counted reliability. Otherwise System 2.

A regime no skill covers shows up as System 2 calls with no skill firing. Those traces seed a new skill, so the
cascade grows at the skill level as well as within one.

**What the standard needs for this** (proposals, through decision 5):
- **A backend descriptor in the skill folder:**
  - which catalog entry it is;
  - its artifact by digest, with large files outside the repository, as Morphogen suggested (§5a gap 3);
  - what it reads, meaning observer fields and history depth;
  - its admission evidence: the calibration record (now proposed) and the judge's verdict id.
- **A shipped verdict is the author's claim.** A host re-runs the admission test in shadow mode on its own traffic
  (§2a).

**Risks to design for:**
- **Routing is itself a classifier.** Picking the wrong skill or situation costs as much as a wrong answer, so routing
  needs its own admission. Overlapping skills need a rule: `trigger_conflict` is declared in the contracts and never
  emitted.
- **Searching many backends against one held-out set multiplies false admissions** (the multiple-comparisons problem).
  Morphogen's per-set verdict budget (§5a gap 2), and fresh seeds where the environment can generate them, are
  prerequisites, not refinements.
- **The search must not slip into tuning backends on the test split.** Dev for search, held-out for the verdict, test
  once.

### From a language model to questions: distillation by question (the user, 2026-12-07) [P]

**The idea.** Distilling a large language model into a decision model is a way to find *which questions must be
answered to reach the objective*. The LLM's work on a scenario (its reasons, what it looked up, what it checked before
acting) names the sub-decisions; each becomes a typed question (choice, yes/no, score). Then each question is its own
function to approximate, and the search for an approximator runs **per question in a scenario**, not per skill: one
question may be answered by a rule (is the order pending?), another by a lookup (which item id matches "the clicky
keyboard"?), another by a decision model or a classifier, and the rest stay with the LLM.

- **It decomposes the policy.** "Exchange the keyboard" becomes: identity verified? order delivered? which item?
  which replacement satisfies the customer's options? confirmed? Each has its own difficulty, data and cost.
- **It makes architecture search tractable.** Searching one model for the whole skill is coarse; per question, cheap
  exact answers take what they can and the expensive approximators only what is left. That is §2c's search, at the
  question's grain.
- **It gives the certificate a finer grain.** Calibration and the gate already work per question (the weakest
  judgment decides). A per-question backend is certified per question.
- **It connects existing pieces:** System 2 writing questions (methodology B3; prior-art.md "What looks new" item 1,
  harness-spec item 32), QA-Emb (questions as features), §2a's compile rule (a question is compiled when its answers
  are consistent and graded right), and the split mode (a question whose answers vary splits the situation).
- **Skill triggering without relying on the LLM** (the user, 2026-12-08; trigger layer 3 unfrozen). Stage 1, built:
  a Claude Code `UserPromptSubmit` hook in the plugin (`cascode hook`, `plugin/hooks/hooks.json`) adds every skill and
  its latest decisions with episode_ids to each prompt; files only, about 0.25 s. Stage 2 is layer 3: the decision
  model chooses which skill a message concerns, with a calibrated abstain threshold. The user's condition: calibrate
  and benchmark it against alternatives before relying on it, on published benchmarks where they exist (ask before
  downloading). Arms: no trigger (descriptions only), always inject (stage 1), keyword/BM25, embedding similarity,
  the decider with abstain. Measures: right skill chosen, false triggers on messages that need none, latency, added
  context. Plugin hooks load under graphboard's launch flags (checked by graphboard, 2026-12-08); under Substrate's
  start.sh the hook needs CASCODE_SKILLS/CASCODE_STATE set (the owner's edit).
  **Benchmark data: MetaTool** (Huang et al., ICLR 2024; github.com/HowieHwong/MetaTool @35e81bb, **MIT**; cloned
  2026-12-08 to `../metatool-dl/src`, 45 MB, outside this repo). Tools stand in for skills (199 tool descriptions).
  Task1, whether a tool is needed: 1,040 queries, 520 positive and 520 negative (the false-trigger measure). Task2
  subtasks, 995 queries each: similar choices, scenarios, reliability (the right tool may be missing from the list:
  the abstain case), multi-tool. 20,615 query-tool pairs for fitting (`all_clean_data.csv`). The queries were
  generated by an LLM, per the paper; held-out splits must be ours (fit and calibrate on all_clean_data minus the
  test queries).
  **What the literature says (searched 2026-12-08, preprints mostly; verify before citing):** for *which* tool, BM25
  over full tool documentation is a hard baseline: ToolRet (ACL Findings 2025) finds BM25 close to BGE-large and
  ahead of ColBERT and COLT on several sets; strong dense embedders (Qwen3-Embedding-8B) lead on ToolRet when
  in-domain; rerankers help inconsistently. For *whether* a tool is needed, recent work finds a model's stated need
  diverges from the true need, and that a light probe or estimator on hidden states, thresholded, decides better
  (WHEN2TOOL arXiv 2605.09252; "To Call or Not to Call" arXiv 2605.00737). So the arms become: BM25 (kept, justified);
  a local dense embedder (to download, with the owner's yes: BGE or Qwen3-Embedding-0.6B); a small classifier on
  embeddings for "needs a skill?" (the narrow-head-on-frozen-features row of §2b); the decision model asked two typed
  questions (needs a skill: noul; which: choice among the retrieved top k), each calibrated.
  **First offline result** (`scripts/trigger_bench.py`, `runs/trigger-metatool`): BM25 with its threshold fitted for
  ≤10% false triggers: test false triggers 12.7%, trigger recall 28%, right skill on messages that need one 21.5%;
  right skill over all 199 when one is needed 41%. Always-list costs about 5.3k tokens per message for 199 skills.
  **Embeddings (Qwen3-Embedding-0.6B via Substrate's local Ollama; no download):** cosine top-1 with a fitted
  threshold: test false triggers 10.0%, trigger recall 87%, right skill when one is needed 70%, right skill over all
  199 71%. A logistic need-classifier on the same embeddings (cross-fitted threshold): false triggers 11.9%, recall
  89%, right skill 68%: no better than the similarity threshold here. BM25's weakness on MetaTool is consistent with
  the literature's caveat (BM25 is strong over *full* documentation; MetaTool's descriptions are one or two lines).
  Qwen3-Embedding-4B is not better: similarity arm 7.3% false triggers, recall 74%, right skill 60%; classifier
  10.0%, 82%, 62%; right skill over all 199 72%. The 0.6B model stays the embedding arm (smaller, faster, as good).
- **Questions become queries** (the user, 2026-12-07) [P]. Many questions found by distillation, or asked by System 2
  online, are answered by an operation, not a model: a graph query over the belief state or the skill graph
  (skill-graph.md: Cypher on the property graph, SPARQL on the RDF projection), a tool lookup, or a reasoning query
  (a rule or an expression evaluated over facts). So a question System 2 asks can be routed like an action: to a
  query first, to a decision model when the answer is a judgment, to System 2 only when neither can. Distillation
  then records, per question, the query that answers it, and a recurring query becomes a compiled test (§2a). The
  first τ² distillation result (one exchange, 18 questions: 9 copy a value, 6 a rule could decide, 2 judgment, 1 a
  missing action) suggests most write questions are queries.
- **Questions as actions, and gaps as capabilities** (the user, 2026-12-07; examples, not rules). The LLM can be
  prompted to reason by asking questions, and asking a question can itself be an action. A question nothing can
  answer yet is a gap, and closing the gap may need a new capability. Examples of where a gap may lead:
  - "What am I looking at?" may be a disambiguation question for a vision-language decision model, or need a new
    observer or module;
  - "How can I affect X?" may need a new action or controller;
  - "Which one?" or "Is it so?" may be a rule, a lookup, a classifier or a decision model.

  So distillation by question can drive the environment profile (observers, actions, modules), not only the
  decider. The first test's tags (`scripts/question_distill.py`) are one provisional coding of this, to revise.
- **First test (τ² retail):** from NIM's train traces, have System 2 list the questions it answered before each write;
  check how many are rules over the transcript, how many are id lookups, and how many need judgment. That share is the
  ceiling on what can leave System 2.

## 2c-bis. Integration routes: implementation options, one measured (the user, 2026-12-08) [P]

Two ways to put Cascode into a system. Both are implementation options with different trade-offs; **the paper
measures one: Cascode owns the loop.**

| | **A: Cascode owns the loop** (built; measured) | **B: Cascode hooks into a harness's loop** (option) |
|---|---|---|
| Tools and actions | declared by the skill | the harness's |
| Gate coverage | every step | where the harness asks (ACP `session/request_permission`) or a hook fires |
| Outcomes | Cascode's (labels, `record_outcome`, events) | none in ACP, UHP, A2A or AG-UI |
| Fits | declared-action tasks: τ², BabyAI, order desk, live services behind gates | open-ended work in a person's interactive session (coding) |

**A: the System 2 executor slot.** System 2 is a headless call: a packet in, a c0 `HandoffResponse` out. Adapters,
each an option: model APIs (NIM today), Claude Code headless (Agent SDK, `--s2-model claude-code/...`, today),
`codex exec`, `gemini -p`, an ACP agent (preferred for agent harnesses: tool calls visible, permission requests
deniable), any UHP server (HarnessRouter Community Edition). **Confined:** an agent harness used as
System 2 gets no tools or read-only ones, an empty config and working directory, and only its reply is used;
otherwise it acts outside the gate. For UHP: `disabledTools` and narrowing per-request grants.

**B: a hook contract of Cascode's own** (prompt, before tool, after tool, stop; decisions allow, deny, rewrite,
ask) with adapters: ACP first (one adapter for Gemini CLI, OpenCode, Copilot CLI natively, Claude and Codex via
adapters; its gate is optional for the agent), native hooks for full coverage (Claude Code, Codex, Gemini CLI,
Cline). Stage 1 of the trigger hook (§2c) is the first piece of this route.

**Protocols checked 2026-12-08** (docs read; details in prior-art.md): UHP runs whole tasks on harnesses, sees
tool calls only after they run, no hooks, no gate; ACP has the only client-side tool gate; AG-UI gates by a draft
interrupt; A2A keeps tools opaque. None has an outcome message. Proposals after real use: to ACP, client-edited
tool input and an outcome message.

**Which standard (the user, 2026-12-08: "whatever works best", not UHP by name): ACP first.** ACP covers both
roles: as a *client*, Cascode drives harnesses as System 2 executors over ACP (many speak it natively; tool calls
reported as they happen; a permission request can be denied, so confinement is enforced by the protocol as well as
by config); as an *agent*, Cascode can be served to ACP clients (Zed, JetBrains and others). UHP stays an option
for remote task running over HTTP from a catalogue of harnesses (HarnessRouter), where ACP's remote transport is
still in progress. If HarnessRouter Community Edition does not work out, Cascode serves the standard that works
best for the purpose (ACP for agents, UHP's facade pattern for task running), each LLM harness behind it, with the
cascade deciding when a task needs the expensive harness at all.

Built order: route A's executor adapters as needed by experiments; route B after Morphogen 8g, starting from the
trigger hook.

## 2d. Reward, feedback and credit assignment: a space to search, not one choice (the user, 2026-12-06) [P]

**Why.** Today the harness learns from per-step labels (oracle, gold, System 2) and keeps reward sealed. That suits
measurement, but in deployment there is no oracle: a self-compiling skill must improve from consequences. Feedback,
credit assignment and the objective have barely been considered so far. There is more than one way to do each, so,
like backends (§2c), they are dimensions to search and judge, not one design to pick.

**What does not change.**
- **Reward never reaches a decision state, packet or prompt** (CLAUDE.md). Feedback trains or gates a backend between
  decisions; it is never shown to the one deciding.
- **The training signal and the judged objective are kept apart** (§5). A backend trained on dev rewards is judged on
  held-out ones, and the judge's metric is the person's, not the one the learner optimised.

### The four dimensions

**1. Feedback source: what signal exists, and when.**

| Source | Density | Delay | Cost | Where it exists |
|---|---|---|---|---|
| Oracle step label (search, gold) | every step | none | free offline | BabyAI, PET dev, order desk |
| System 2 audit or answer | per call | none | a System 2 call | everywhere |
| Episode reward or success | per episode | end of episode | free | games, benchmarks |
| Person's approval, correction or edit | sparse | minutes to days | the person's time | deployment (Substrate gates, `/v1/s1/outcome`) |
| Implicit outcome (undo, retry, abandonment, a later step failing) | sparse, noisy | variable | free | deployment |
| Preference between two outcomes | per comparison | none | the person or System 2 | anywhere, when asked |

**2. Credit assignment: which decision a delayed signal belongs to.**
- Per-step labels need none. That is why they were used first.
- Monte Carlo return over the episode; TD(λ) and eligibility traces; n-step returns.
- Hindsight relabelling: what goal did this trajectory achieve? (Dense for BabyAI's goal family.)
- Counterfactual replay from snapshots: BabyAI and Mario can restore state, so "would the other action have
  succeeded?" can be answered by search. That is the oracle labeller, seen as a credit assigner.
- System 2 as the credit assigner: ask it which step was the mistake, given the whole trace. This is cheap, wrong
  sometimes, and itself needs admission.
- Per-situation counting (§2a): credit goes to the situation's policy, not to a single step.

**3. Objective: one number or several.** The pair has several objectives by nature:
- success or reward;
- System 2 calls, meaning money and latency;
- wrong actions, weighted by risk (irreversible ones count far more);
- the person's load (holds, reviews);
- latency per decision.

Multi-objective RL (MORL) offers several ways to handle them:
- **A fixed scalarisation:** a weighted sum, with prices from the person. The gate's ε becomes a derived quantity,
  not a hand-set one.
- **Constraints:** maximise success subject to wrong-rate ≤ ε per risk level. This is what the calibrated gate does
  now, as a constrained MDP in its simplest form.
- **Lexicographic order:** safety first, then success, then cost.
- **A Pareto front:** learn policies across the trade-off (envelope or conditioned MORL), and let the person pick the
  point. This also answers "which ε per risk level" (CLAUDE.md, open) by showing the front instead of guessing.
- **Preferences elicited from the person:** pairwise choices between outcomes fit the weights. That fits "the
  objective is a person's" (§5) most directly.

**4. The learner: what the feedback updates.**
- The gate only: thresholds, and per-situation reliability counts (what exists now).
- The cascade's routing (which tier answers in which situation): a contextual bandit with the System 2 price as the
  cost.
- A backend's policy: a bandit, Q-learning on situations, PPO, or imitation with reward weighting (§2b candidates).
- The skill's text or code: generators behind the judge (GEPA, a coding agent writing `policy.py`), with reward as
  their search signal (§5).

### Reward as a module, and progress by distance (the user, 2026-12-06) [P]

**Reward is tied to the environment only at its source.** A reward module (`cascode/reward/`, not built) emits a
vector of signals per step, from three kinds of component:
- **native:** the environment's own reward or success, passed through, and sealed as now;
- **observational:** computed on the observation the observer already produces, usable in any environment. Two kinds:
  - progress toward each goal;
  - constraint checks;
- **harness costs:** System 2 calls, latency, and the risk of the action taken.

A skill declares which components apply, the way it declares triggers. Turning the vector into one number, a
constraint or a front is a separate step (dimension 3). The module runs outside the decision state, like the
evaluator.

**Progress by vector distance** (the user's idea). Embed the state after each step, and each goal state or value to
uphold. Let the potential Φ_k(s) = −d(e(s), e(goal_k)) for each k.
- **The signal is the change:** γΦ_k(s′) − Φ_k(s). That is potential-based shaping (Ng, Harada & Russell 1999): it
  leaves the optimal policy unchanged and cannot be farmed by hovering near a goal. One potential per goal or value
  gives the reward vector MORL needs.
- **Values to uphold work better as checks than as distances:** predicates where the value can be stated (hard
  constraints), and classifiers where it cannot (soft, with admission like any backend). Their outputs are costs in a
  constrained MDP, which is what the calibrated gate already is in its simplest form.
- **Embedding distance is not progress:** a state with the key in view may sit behind a locked door. So the proxy must
  pass an admission test. On BabyAI the search oracle gives the true remaining distance, so measure how well embedding
  progress tracks it: the correlation, and AUROC against the oracle's optimal/wrong step labels, on recorded traces,
  offline. Alternatives to compare: a learned temporal distance (steps-to-goal regressed from trajectories) and
  successor features.
- **The cheapest use is a stall monitor:** no progress toward any goal for k steps means hand off to System 2. Flash
  looped in 1,104 of 2,574 BabyAI steps, and a stall monitor catches that with no learning.
- **Embedding distance is one sensor among several** (the user, 2026-12-06). All are observational components, and
  all are admitted the same way, against the oracle's distance where one exists:
  - **embedding distance** to the goal text, or to goal states seen in experience;
  - **learned steps-to-go,** from hindsight in successful episodes;
  - **structured distance** on a map or graph built from experience, with predicted state changes (see below);
  - **questions to the decision model,** one per objective, all in one request (the systemone wire takes several,
    and Flash answers them in one forward pass):
    - `score`: "how close is the mission to done, 0-4";
    - `noul`: "did the last step move toward X";
    - `choice`: "which goal did this step serve".

    Probabilities come back per objective, so one call gives a calibrated progress vector. Judging "closer or not"
    may be easier for the model than choosing the move (Flash's move choice on BabyAI: AUROC 0.41), but that has to
    be measured;
  - **System 2 as a critic,** asked rarely, as the expensive sensor that the cheap ones are distilled from.
- **Graph reasoning from experience** (the user, 2026-12-06). Build a graph of states and actions from traces, learn
  to predict a state change (s, a) → s′, then pick the action whose predicted s′ shrinks the distance most. That is
  model-based planning, and it lets System 1 act on a predicted next state instead of guessing. It connects to the
  user's graph agent (memory: graph-agent-mape-k) and mapkit's maps. Other routes to the same end: a learned value
  function, and search over a learned model as in MuZero.
- **Goodhart:** a learner optimising the proxy can move closer in embedding space without real progress. So the
  judge's metric stays the sealed success, never the proxy.

### Novelty, surprise and free energy (the user, 2026-12-07) [P]

Three signals, only the first of which existed:

| Signal | Asks | Status | Use |
|---|---|---|---|
| **Novelty** | have I seen a state like this? (distance to dev states) | built (M3, `cascode/novelty.py`); not yet on τ² | gate: an unfamiliar state goes to System 2 |
| **Surprise** (prediction error) | did what I expected happen? | first form built 2026-12-07 | gate: the outcome was not expected, so hand over; monitor: rising surprise over episodes means shift |
| **Free energy** (active inference: surprise with an explicit model of uncertainty) | which action would most reduce my uncertainty? | not built | choose which question to ask or lookup to do next: questions as actions, closing gaps on purpose (§2c) |

- **Surprise, first form (model-free):** an action System 1 ran, confidently, came back as an error. In the pair the
  next step goes to System 2 (handoff reason `surprise`). Why first: on τ² train traces (2026-12-07), **57 of 143
  actions System 1 executed returned errors**, nearly all the adapter's "already called" refusal, and System 1 then
  repeated the same lookup: writing the refusal into the transcript did not change its choice.
- **Later forms predict the outcome:** a forward model (s, a) → s′ (the graph reasoning above) gives prediction error
  on successful steps too: the lookup returned an order in an unexpected status, the customer refused.
- **For the compile rule (§2a):** compile only where surprise stays low; a situation whose outcomes keep surprising is
  not ready.
- **Expected information gain** is the free-energy route to choosing questions: ask the question whose answer most
  narrows the decision. That is distillation by question (§2c) run forward, at decision time.

### A belief state, toward active inference (the user, 2026-12-07) [P, research]

**The idea.** Move the agent's state from "the observation as given" to a **belief state**: probabilities over what is
true (a POMDP belief). Active inference is one way to act on it: choose actions that reach the goal *and* reduce
uncertainty. An epistemic graph world model is a natural home for it.

**What exists, seen this way:** the decision model's typed answers are beliefs about facts ("order pending: 0.93");
calibration makes them honest; the gate acts when the belief about an action is strong enough. **What is missing:**
beliefs that persist and update. Today they are recomputed from the transcript every step and dropped.

**A belief graph (proposal):**
- nodes are facts with probabilities (identity verified, order status, which item is meant, confirmation given);
- edges are dependencies (an exchange needs identity, a delivered status, the item, a confirmation);
- updates come from tool results, the customer's words through the decision model, and System 2;
- the next step is the question or lookup with the highest expected information gain about the next action's
  preconditions; the action runs once every precondition is confident;
- surprise is an observation that disagrees with a confident belief.

It would have prevented the repeated lookups seen on τ²: "order details known: 1.0" makes that lookup's expected
gain zero. Homes already exist: `research-world-modeler.md` and graphboard's map. The nodes come from distillation by
question (§2c): the questions System 2 answers before a write are the facts.

**The τ² test (smallest real one):**
1. From the question-distillation results, choose about five facts per write type (exchange, return, cancel, modify).
2. A factored belief state for them, updated by tool results (deterministic) and the decision model's answers
   (probabilistic, calibrated); shown to System 1 as fields, and to System 2 in its packet.
3. A chooser: next step = the lookup or question with the highest expected information gain over the pending write's
   preconditions; System 1 or System 2 only decides what the beliefs leave open.
4. Compare with the plain pair on the same train tasks: repeated lookups, System 2 calls per episode, wrong writes,
   success (the §2b objectives together).
5. **Learn transition probabilities in the same graph** (the user, 2026-12-07): edges across a step, labelled by action,
   P(fact′ | relevant facts, action), as a dynamic Bayesian network (a factored MDP). Each edge holds counts (a
   Dirichlet posterior), so it carries the probability and how sure it is. Tool transitions are nearly deterministic
   (learned from a few examples, or declared); the customer's are stochastic (confirms, changes their mind) and
   need many traces. Learn from train traces; measure prediction on held-out train tasks (log-likelihood of the next
   facts, and calibration of the predicted outcome). Uses: surprise in its full form (a low-probability outcome, not
   only an error), planning the shortest route to a write's preconditions, and the compile rule (a situation whose
   transitions are well estimated and stable is ready). Depends on a small fact set; when surprises show a fact is
   missing, the fact set grows (the split mode, §2a). It joins §2b item 7 (context trees) and the forward model
   above into one structure.

Cost and scope: full active inference is expensive and easy to over-build; this stays in plan §0's research row until
the test shows a gain on the core objectives.

### The front, first look (2026-12-06), `runs/fronts/pet-spacy.json`

- **PET-spaCy test, System 2 assumed right** (a best case for the pair). The table gives the share of spans wrong at
  each share sent to System 2:

  | Sent to System 2 | 0% | 20% | 40% | 60% | 80% |
  |---|---|---|---|---|---|
  | Span classifier | 28.2% | 17.5% | 10.2% | 5.3% | 1.2% |
  | Decision model | 32.4% | 28.7% | 19.7% | 10.2% | 4.5% |

  - On dev (out of fold), the classifier at 60% sent is 2.3% wrong; on test it is 5.3%. That is the dev-to-test
    shift again, so choose on dev and expect test to be worse.
- **BabyAI cannot be swept offline:** a different threshold changes the trajectory. The recorded arms are points:
  - Haiku alone: 47/50 at 18 System 2 calls per episode;
  - the step pairs: 27-29/50 at 5;
  - the hint pairs: 11-13/50 at 2, invalid, being rerun;
  - Flash alone: 6/50 at 0.

  There is no middle ground yet: cutting System 2 calls costs successes almost one for one.

### The searched space

A configuration is (feedback source × credit assignment × objective form × learner). Most cells are cheap to try
offline on recorded traces. Each is judged like a backend (§2b): on held-out episodes, against the person's objective,
with the System 2 call-rate curve as the headline. The verdict table of §2c gains these columns.

### First steps, smallest first

1. **A cost model for the gate,** from prices the person sets: value of success, cost of a wrong action per risk level,
   price of a System 2 call. Re-read the BabyAI pair result through it (about 4× fewer calls for about 20 fewer
   successes out of 50). Output: the threshold that maximises expected net value per risk, next to the ε threshold.
2. **Show the front, not a point:** the System 2 call rate against success or wrong rate, across gate thresholds and
   backends, on recorded runs. The person chooses ε from it.
3. **A contextual bandit for routing** between the tiers that exist (cache, classifier, decision model, System 2), on
   recorded doclabel and BabyAI traces, with the cost model as reward.
4. **Online outcomes on new documents** (PET's dev-to-test shift): feedback from System 2 or the person on each new
   document updates the per-situation counts as it arrives. Measure whether the gate stays honest under shift.
5. **An RL backend on BabyAI** (tabular or Q-learning on situations, then PPO), from episode reward on dev seeds, with
   hindsight relabelling and counterfactual replay as the credit assigners to compare.

### Risks
- **Reward hacking and Goodhart:** keep the learner's signal apart from the judge's metric, and red-team where a
  learner can reach the scorer.
- **Sparse, delayed feedback means slow, high-variance learning.** Labels where they exist; reward where they don't.
- **Feedback from System 2 inherits System 2's errors.** Audit it against the oracle where an oracle exists.
- **Implicit feedback is biased by what the system already does** (it only sees outcomes of actions it took). This
  calls for off-policy correction (inverse propensity weighting) or deliberate exploration, budgeted by risk.
- **Multiple comparisons again:** searching four dimensions against one held-out set (§2c).

## 2e. System 2 generates reusable artifacts; feedback admits them (the user, 2026-12-06) [P]

**The correction.** The harness had been using System 2 as a bigger guesser: each handoff returned one answer, and
arms compared its accuracy with System 1's, as though System 2 were calibrated the same way. That was never the
intent. On PET, System 2 alone is *worse* than System 1: NIM Nemotron VL 0.658, the decider 0.676, the span
classifier 0.718 (harness-spec item 29), so trusting its answers teaches the wrong thing. The user: "the larger model
is there to reason and generate a reusable solution like a rule or something, not just give a best guess", and
"it's not just rules".

**System 2's job is to make future work cheaper, with claims that can be checked.** Its answer to the case in front
of it matters least. Every output is an **artifact**:
`{kind, scope (a precondition over observer fields), payload, claim, evidence (trace ids), rationale}`. The claim
makes it falsifiable, for example "where this fires, Activity is right at least 95% of the time" or "this question
separates Actor from not-Actor". **Feedback, not System 2's authority, admits it.** Outcomes are people's
corrections (`/v1/s1/outcome`), the oracle where one exists, or delayed consequences (§2d). Admission is on cases the
generator never saw, and Morphogen judges it. System 2 is judged as a generator, by how many of its artifacts are
admitted and how far its own call rate falls. It is not judged as an answerer.

**The kinds of artifact, cheapest to check first:**

| | kind | what it is | how it is checked |
|---|---|---|---|
| answers directly (cascade tiers) | rule | precondition -> action | precision where it fires, on held-back outcomes |
| | guard | precondition -> always hand off (or refuse) | the error rate it removes; what it costs in handoffs |
| | lexicon / gazetteer | word lists (Activity verbs, Data nouns, role nouns) used by rules, kNN, the classifier | lift on held-back cases |
| | prototype | a few curated cases per class with a one-line reason, for kNN | kNN accuracy against raw cases |
| | small program | a regex, a parse-tree pattern, a scorer (sandboxed) | as a rule; contract tests |
| makes cheaper tiers smarter | question | a new yes/no question for the decision model, answered locally from then on | AUROC of its score on held-back labels |
| | feature / observer field | a new field every tier sees | admission lift (§2b) |
| | situation | a split where System 1's errors cluster | per-situation calibration (§2a) |
| | training data | contrastive pairs, counterfactuals, hard negatives for the head or a fine-tune | held-out gain only, never trusted as labels |
| about the task | clarification | boundary definitions for SKILL.md, the ontology or the decider's instructions | held-back accuracy with and without |
| | procedure / option | a multi-step controller (BabyAI "go to the red key") | success at a lower System 2 rate |
| | world-model piece | action-effect rules, preconditions, a graph a planner searches (§2d) | prediction accuracy on held-back transitions |
| | progress sensor / constraint | a subgoal checklist or potential function (§2d) | correlation with true progress; F1 for stalls |
| steers learning | label request | which cases a person should label to settle the most candidate artifacts at once | artifacts settled per label |
| | test case | regression and adversarial cases any future policy must pass | kept sealed by the judge |

**The loop:**
1. A handoff, or a batch of System 1's recent mistakes, goes to System 2 as evidence. This happens between episodes,
   in the generator role (§5), never in a decision prompt.
2. System 2 writes artifacts.
3. The artifacts run in shadow until enough outcomes exist.
4. The judge admits the artifacts whose claims hold on cases never shown to the generator.
5. Admitted artifacts take their share of steps, or sharpen the tiers below.
6. System 2's call rate falls (§2: the headline curve).

Rejected artifacts and their failures go back to the generator as evidence.

**Trust is graded, not admitted (the user, 2026-12-07).**
- Every artifact carries a trust estimate that moves with outcomes, for example a Beta posterior over where it
  fires. Trust is in the gate's currency, calibrated P(right).
- Per decision, the most trusted applicable source wins: the classifier, the decider or a rule. Guards lower the trust
  of what they cover.
- Below the risk threshold, the decision goes to System 2 or a person.
- A new artifact acts only where everything else is unsure, and earns a wider reach as its outcomes accumulate.
  Drift lowers its trust again.
- Lifecycle (shadow, advisory, gated, trusted) is a reading of trust, not a separate gate.
- Open: a prior from System 2's own claim, discounted by how well its past claims held (harness-spec item 30: 44
  points overconfident); trust per situation.
- First result: harness-spec item 31.

**Two rules:**
- System 2 may see labels as evidence only in the generator role. Labels never reach a decision state (CLAUDE.md).
- An artifact never grades itself. Admission is the judge's, on held-back outcomes (§5).

**First test (PET, built 2026-12-06): `scripts/s2_artifacts_eval.py`.**
- Kinds tested: rules, guards and lexicons over parser fields.
- Evidence: the span classifier's out-of-fold mistakes on half the dev documents.
- Admission: on the other half.
- Judged once on test.
- The cascade: admitted rules, then guards, then the classifier.
- Report: coverage, the rules' error rate, accuracy against the classifier alone, and the share sent to a person.

Questions, clarifications and training data come next. They need the decision model's or the classifier's own runs to
be checked.

## 3. Skills: converge on the system1-skills standard

- `skills/babyai` and `skills/order-desk` use the SystemOneHarness format (`system1/manifest.yaml`,
  `config.yaml`, `triggers.yaml`), which is being phased out anyway. **[D]** Convert them to standard v0
  (`system1.yaml`, `observers/`, `scripts/`, `tests/`, `cases/`) as part of that phase-out, and run them with
  our own core (`cascode/core/`) as the runner.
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

## 5a. Does Morphogen fit the judge role as it is? (read 2026-12-06, not yet tried)

Read: `../Morphogen/morphogen/judge.py` (module doc), `project.py` (`CellDoc`, `parse_better`), `request.py`
(module doc), at commit `9769a0b`. It fits more closely than expected; most of what section 5 asks for exists:

| Section 5 needs | Morphogen has |
|---|---|
| rules the generator cannot edit | rules from the base commit; default deny on files outside `change` |
| fresh held-out cases | **a fresh random seed every round** (`MORPHOGEN_SEED`), shared by base and candidate: the workload can draw new BabyAI or Mario seeds from it, so held-out data does not wear out for generated environments |
| "System 2 call rate lower, success no worse" | `better` takes several metrics: a primary one and others with `max_regression` (e.g. `{s2_rate: {lower: true}, success: {higher: true, max_regression: 0.02}}`) |
| a score the candidate cannot print | a `score` command from the base, in its own process, with private answers given only to it |
| noisy, stochastic runs | paired rounds in alternating order, sign test p <= 0.01, more rounds on close calls |
| behaviour may change | `same_output` is optional (needed off: a new policy changes what the agent does) |
| model calls counted outside the candidate | `serve.py` gateway and meter (Bifrost) |
| a cap on spend | `budget.probes_per_day` |
| the system must not get worse | the system guard on the parent cell |

So **no change to Morphogen is needed to start**: step 4 is the test. Expected gaps, to confirm by trying
before proposing anything to Morphogen (by pull request there, its rule):

1. **Cost per round.** Each round runs base and candidate, each a batch of episodes with System 2 calls.
   System 2 on the Claude plan (`claude-code/haiku`) bypasses the gateway meter. Options: run judge rounds with
   a free gateway model as System 2, or have the workload report its own usage (which can never decide a
   verdict, by Morphogen's rule). [U]
2. **Fixed held-out sets wear out.** Fresh seeds solve it for BabyAI and Mario, not for tau2-bench's fixed
   tasks. Morphogen has a daily probe budget but, as far as read, no count of verdicts per held-out set. [U]
3. **The workload is our harness at the base commit.** The cell's `change` must be only the skill's files
   (`skills/babyai/**`), so the runner, evaluator and oracle always come from the base. Generated binary
   artifacts (a kNN index) inside `change`: check they are allowed. [U]

**Morphogen's answer (2026-12-06, from its session, checked in its code at 9769a0b, nothing run).** None of the three is
fully handled, and there are two more gaps.
- **Gap 1, cost: half there.**
  - `metered.*` metrics are counted at the operator's gateway, and a judged run has no network except the gateway.
    So a System 2 call made inside the run is counted, or it fails.
  - What's missing is the route for Claude Code on the subscription through that gateway (unchecked).
  - Calls made outside the run are invisible to the judge.
  - Our option of a free gateway model as System 2 during judge rounds works today.
- **Gap 2, wear-out: not handled.**
  - There is no budget per held-out set.
  - A fixed set scored the same way every round makes the sign test measure only rerun noise.
  - Fresh BabyAI seeds work only if the episodes come from `MORPHOGEN_SEED`, and the environment and generator stay
    outside `change`.
  - The test then runs across rounds (4-12 pairs, coarse). Results per episode would add power; Morphogen sketched
    this for mapkit, but it isn't built.
- **Gap 3, binaries: allowed, not safe.**
  - There is no content check and no size limit, and nothing handles Git LFS.
  - A built artifact can hold memorised answers.
  - Their suggestion, not built: a content-addressed store outside the repository, with only the digest in `change`,
    verified by a loader that comes from the base.
- **New gap 4, "at fixed success" is weaker than it sounds.** `max_regression` fails a change only when a regression is
  shown (`_compare`, `judge.py:686-690`). That is "not shown worse", not "shown no worse", so with few rounds a real
  drop can pass. Until a non-inferiority test exists: use more rounds, and check `gain: absolute` (the default is
  relative).
- **New gap 5, who picks the base.** The local judge accepts any ref as the base, so a generator could commit
  weaker rules and name that commit. Verdicts that admit a change must use GitHub CI's pull-request base or the
  intake path, where only the owner moves the base. Not the local MCP judge.
- **Caveats for our first cell** (Morphogen's follow-up):
  - With a free gateway model as System 2, a verdict is about System 1 paired with that model. Where System 2's
    answers shape what System 1 does next, the call rate under Claude Code can differ. Say so in the cell's description
    and set its `simulates` field.
  - Until a "shown no worse" test exists, a pass means "no drop in success detected at N rounds". Record N with each
    verdict here.
- **Morphogen's correction later the same day.** Its earlier answers were read from a checkout 39 commits behind main.
  The substance holds, but three things changed:
  - **The cell format.** `morphogen.yaml` is gone. A cell is now `spec.morphogen` on a Backstage entity in
    `catalog-info.yaml`, with project settings on one System entity; `morphogen.local.yaml` is unchanged. See its
    README and `schemas/morphogen-spec.v1.json` before writing our cell.
  - **Gap 5 (who picks the base) is closed** (#117, #119). A verdict is taken only against the trunk or a commit on it,
    and only the operator's `morphogen.local.yaml` names the trunk. Admitting through CI or intake still stands, because
    an agent that can commit to main gets past this.
  - **Per-episode results are being built** (its PLAN 8b): `per_case` with a group per case in the scorer's JSON. Case
    ids must be unique per round (seed plus episode index), and base and candidate are scored on the same ids. This is
    for `scored.*` metrics only. Our primary metric, System 2 calls, is `metered.*`, so it keeps the coarse test across
    rounds unless the meter reports per episode. Morphogen offered to build that; ask when the first cell is written.
  - **Morphogen's plan now has three roles**, each under its own Unix user: an improver (MAPE-K), an adversary that
    proposes cheats, intent tests and fresh held-out cases, and a deterministic judge. See its BRIEF.md "Three roles,
    two boundaries".
- **First cell tried on 2026-12-06, and it works** (`docs/integrations/morphogen-cells.md`): `doclabel-skill` in
  `catalog-info.yaml`. The base measured cleanly; a worse candidate failed per case; an edit to the scorer was
  denied; the evidence log verifies. Two Morphogen bugs were found and reported. Metering waits on a way for
  containerised runs to reach the decision model on the host GPU.
- On thresholds: the scorer runs from the base and applies the candidate's fixed threshold to the private data. It
  never chooses a threshold there.

## 5b. mapkit, now graphboard (read 2026-12-06; renamed 2026-12-07)

The user is building mapkit as a better-designed replacement for the Kernel ("likely beating cognee/graphiti"),
and has been making sure it is good agent memory, also for this harness. Where it could fit, none decided:

- **The Knowledge / memory module** of architecture.md (BabyAI's spatial memory; facts with sources).
- **A generator of world-model rules.** Its `experience` pack already reads **this harness's traces**
  (`packs/experience/scripts/traces.py`: "Episode files from dual-process harness traces"; only what the agent
  saw, nothing from an evaluator) and learns decision trees over observer features for what each action
  changes, each rule with how often it held on held-back episodes. Tree branches are rule-based situations with
  counts: the shape section 2a needs. That is a generate-side
  procedure whose output (action-effect rules) could feed controllers and preconditions; Morphogen would judge it.
- **A shared calibration record.** Its `calibrate.py` writes `decision/1` records ("shared in shape with anything
  else that asks a decision model") and uses this harness's method, copied from `cascode/calibration/fit.py`
  (isotonic curve, widest region whose Wilson upper bound is within the target), plus one addition: the
  accepted region never reaches where the curve says the other answer is as likely. Worth taking back here,
  and agreeing one record format before either side grows.
- **Same-or-new** (`same.py`): the decider asked whether a mention refers to a stored item, with calibrated
  lines and user labels recorded. This is the case-matching question of section 2a.
- **Mapping the harness itself.** Its design module (slots, options, catalogs, parameters) fits "the System 1
  slot and its fillers".

**Shared hardware.** mapkit runs k2 (LM Studio, about 6 GB on the GPU) beside the decider, so the decider now
serves with `-ngl 4` (mapkit `HANDOFF.md`, 2026-12-05: decider on CPU vs GPU changed 2 of 96 verdicts there).
Calibration is bound to the model *as served*, but `summary.json` records only the GGUF name, not how it was
served. Until the runner records it, each M9 run directory gets a `serving.txt` (the server's command line),
and dev and test runs must use the same serving.

## 6. Environments: a pluggable layer, aligned with benchmarks

"The harness edge" is mostly the environment. Make it pluggable, but **only along the shapes that
off-the-shelf benchmarks already have**, so every environment arrives with its own grader.

**The contract** (what `cascode/envs/` already roughly is): `reset(seed)`, `observe() -> Observation`,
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

### 6a. Mario: an unknown environment the harness adapts to (the user, 2026-12-08) [P]

"Throw the harness at anything and let it adapt to build out observers and controllers." Super Mario Bros through
an existing environment with the user's own ROM: stable-retro (Farama's fork of gym-retro; the ROM is imported
by the user, the game's integration gives reward and done) is the candidate, not a package that bundles the ROM.
The harness starts from raw frames and buttons only. **Vision, not RAM (the user, 2026-12-09):** reading RAM is a
hack that only works for a game someone has mapped; the agent should see the screen and decide for itself how to
understand it (the user has suggestions for an arbitrary-game vision approach, to be added here). RAM stays allowed
for one thing only: a sealed check that a vision-built observer is right, never an input to a decision. System 2
writes the observer (positions of Mario, enemies, gaps, found from pixels) and the controller (button sequences as
actions); Morphogen judges each version on the game's own reward, which needs no key, no customer simulator and no
LLM judge (the opposite of τ², Changes 20). Real time at the frame rate, so System 1 decides every few frames. After
the Substrate launch (the user, 2026-12-08).

Verified 2026-12-09 at PyPI: stable-retro 1.0.2 (Python >=3.11,<3.15, manylinux x86_64 wheels for 3.12; no bundled
ROMs). Not verified: its Super Mario Bros integration (reward, done). The ROM is the user's own, imported locally
and never committed, put in a run directory or put in `results/`; tests stay offline and need no ROM.

**Build the generic emulator environment first, Mario as its first game [P].** What the harness must show is that
System 2 can add observers and actuators it did not have. An adapter over stable-retro that exposes frames and the
buttons, and nothing game-specific, gives that for any game it supports, and a second environment for the paper.

### 6b. Questions as operations (the user, 2026-12-09) [P]

Thinking is asking questions. Instead of the free-form reasoning trace recent models are trained to emit, System 2
asks better questions and each question is turned into an operation: something that can be run, versioned, tested and
judged. Already so in this harness: a skill is a set of questions the decision model answers, and its confidence
in the answers routes the decision. The proposal is to make it the unit of compilation:
- BabyAI: "is there a wall ahead?" is an observer field, and its answer selects a move.
- Mario, from pixels: "is there a gap within the next few tiles?" is a vision observer; its answer selects
  "run and jump" as a controller action.
- A trace becomes a list of questions asked and answers found, which can be replayed and tested, unlike prose.

What would show it: on an unfamiliar game, the questions System 2 writes (a) become observers that pass a sealed
check against ground truth, (b) lower the System 2 call rate over episodes, and (c) beat the same System 2 reasoning
freely. (c) is the control that makes it a claim about questions and not about extra compute. Candidate central idea
for the paper (plan §0 scope: proposal only; nothing here is decided).

## 7. Build order

Each step ends in a measurement; later steps may change with what earlier ones show.

1. **Finish M9 on BabyAI** with the current skill: local Flash v1.3 alone; Haiku alone **twice**, with and
   without thinking (39/50 without; the earlier 46/50 had it), and the pairs with each; BALROG as reference.
   Measure the label rule's partial-observability error rate. `cascode watch` with the actor per step.
1b. **The situation test** of section 2a, on the dev labels from step 1.
2. **Tier field in the trace and two cheap tiers:** an exact cache and a kNN, each a `Decider`, fed by System
   2's decisions on dev seeds only. Plot System 2 call rate and success over episodes. This is the first
   version of the headline curve.
3. **Convert `skills/babyai` to system1-skills v0** [D] and run it through `cascode/core` as the runner, with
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
| **An implementation** | this repository (`cascode/`), with Morphogen as the judge | the runner, the cascade, the gate, the environment layer, the generate loop |

The paper needs the second environment (step 6) before it is written; the standard proposals need the
measurement behind each one.

## 7c. Integration milestone I1: doclabel live in a Substrate stack (decided 2026-12-06)

**The owner:** "get a Substrate stack stood up integrating everything and using free models to run/improve".
Decided:
- this session edits `../Substrate` on a branch, under that repository's rules, committing only when asked;
- the first loop is doclabel on PET.

**The loop:**
1. mapkit's candidate spans come in as files.
2. The harness decides each span, served as `POST /v1/s1/decide`. The span classifier or the decider goes first;
   NIM (Nemotron VL) is System 2 for what the gate holds.
3. Held items become Substrate proposals at a `propose` gate, decided by a person.
4. Outcomes come back as labelled decisions (`POST /v1/s1/outcome`, source `human` or `s2_audit`).
5. Periodically a refit or a skill change is proposed. The generator is separate from the judge.
6. Morphogen judges the change in Podman on held-out documents, and it is promoted only on a pass.

**Models:** all free.
- NIM for System 2 and the large models;
- the local decider on the GPU, one GPU model at a time;
- embeddings locally on the CPU (the GTX 1070 is the shared bottleneck);
- every call through Substrate's bifrost gateway, under a key per caller.

**Build order:**
1. **Here:** the harness as a service (`cascode serve`: decide, outcome, health) and a container image. The same
   image serves Morphogen's Podman runs.
2. **In Substrate, on a branch:**
   - compose services for the harness and the decider;
   - NIM as a gateway provider;
   - keys for the harness, mapkit and Morphogen;
   - the decider behind the gateway (`openai_passthrough`).
3. **The doclabel loop wired through Substrate's environment:** a topic for candidates, a `propose` queue for held
   spans, outcomes back.
4. **The improve step:** a refit from outcomes, and a Morphogen verdict in Podman on held-out PET documents.

**Done when:** a PET document goes in, its spans are decided or held, a person's decisions come back as labels, and
a refit is proposed and judged. The whole loop runs on free models, with every call counted by the gateway.

## 8. Decisions for the user

1. Convert our skills to the system1-skills standard (section 3)? **Decided 2026-12-07 (the user): read both.**
   The harness loads standard v0 skills as well as its own layout; `new-skill` writes the standard; what the standard
   lacks goes under `x-cascode` and is proposed to it (`docs/integrations/standard-proposals.md`). Then the same day
   (the user): the old layout is dropped; the standard is the only one, the built-in skills converted.
2. Write episodes in OpenEnv's record format and keep an OpenEnv adapter as optional (section 6)? **Decided
   2026-12-07 (the user): yes, OpenEnv at the edge only.** Public OpenEnv environments may be used to train and test.
   Recommended: yes; it revisits the 2026-12-02 decision only at the edge.
3. Unfreeze manifest staleness now, since the build graph depends on it? Recommended: yes, in its smallest
   form (hashes recorded, stale flagged, nothing automatic).
4. Mario's bundled ROM.
5. Where proposals to the standard go: the system1-skills repository directly, or through MetaSoar's
   decision log.
6. Prices for the cost model (section 2d step 1): the value of a success, the cost of a wrong action per risk level,
   and the price of a System 2 call. Or: show the front first (step 2) and choose from it.

Decided 2026-12-06: Morphogen is the judge only; generate and judge are separate procedures; the objective
is a person's (section 5).

Corrected 2026-12-08 (the user): that was always meant as "generate and judge are separate", not "Morphogen only
judges". Morphogen is a full MAPE-K system over a cell (its BRIEF: Improver, Adversary, Judge, each its own user;
reactive monitoring and agents in the Improver; the Judge deterministic and segregated). A cell is a
MAPE-K-managed component. Substrate is the package that wires Morphogen, graphboard and several agents into one
stack; it is not a separate manager agent (architecture §10, Changes 2026-12-08).

Corrected 2026-12-12 (the user, Substrate S-239): there is a separate manager after all, one level up. It lives in
Substrate and is the agent the person talks to; Morphogen stays MAPE-K over a cell with its segregated judge, and
graphboard becomes skills and tools the manager loads (architecture §10, the 2026-12-12 correction).

Corrected 2026-12-12 again (the user, Substrate S-242): Morphogen is the judge plus practice scoring, not a MAPE-K
system with its own planner. Every agent runs the loop; proposers (the person, an agent, a specialist, an optimizer)
make candidates and only a verdict lets one in (architecture §10, the second 2026-12-12 correction).

Still frozen: c0 duplication, trigger layer 3, the ladder. GEPA as a frozen item is replaced by section 5: it
is one generator behind the judge, used when wanted.

## Proposals 2026-12-10 (from the user; proposals only, nothing built)

Recorded as proposals, not decisions.

**(a) Packages as plugins.** Every package (Cascode, graphboard, Morphogen) ships a Claude Code plugin (skills, agents, MCP
server, hooks), so Substrate's agent bootstraps by installing plugins. The plugin manifest is the contract between
packages, which fits "decouple by files". Cascode and Morphogen have one; graphboard is getting one.

**(b) Hypothesis learning and template gap-filling.** The harness's learning resembles Soar chunking and explanation-based
learning: an impasse is S1 abstaining, the expert is S2, the chunk is a stored case. Make it an explicit abduction,
deduction, induction loop in which gaps are template blanks in a graph: "___ would explain why O", "if H then ___",
"A:B :: C:___", "every X that ___ also ___", "___ contradicts ___". A belief is a hypothesis that survived a test; the
agent generates, a separate judge tests. Measure: gaps closed per test, and the call rate falling.

**(c) LLM-call policy as a cascade decision.** Choose the model tier, inline or subagent, parallel or sequential, and
effort. Reward = a judged quality gate first, then billed cost from the API usage fields (cache write 1.25x or 2x,
cache read 0.1x, input, output), plus weighted wall-clock, plus a penalty for context left behind for later turns.
Reward never reaches the decision.

**(d) Environment views.** The environment contract (streams, observers, encoders, serializers; actors, models, cascade;
feedback and reward; objects, tools, MCP, actions; context control; plus objective and termination, memory and state,
budget, permissions and boundary, ledger and audit, escalation, clock) gets an HTML/JS view per environment. A person is
another observer and actor: views subscribe to the event stream and send actions and feedback through the same
permission gates. Agents may modify their own views and preference views; the judge, ledger and audit views are
operator-owned and locked. Views render the stream and are never a source of truth; view changes are versioned like
skills. The contract belongs in Cascode's spec; the view runtime in Substrate or graphboard's dashboard. MCP Apps is a
candidate packaging [U].
The contract is drafted in [environment-views.md](environment-views.md) [P] (2026-12-11); Substrate's desktop has a
first version (the launcher of environments, a chat view to the main agent and its sub-agents) on its main.

## Proposals 2026-12-17 (from the user; proposals only, nothing built)

**(e) Context squashing for a slow local System 2.** The user, on a voice call: "it's one of those things that works on
System 2 and can be a learned automation that optimizes." Keep System 2's context append-only under a frozen header,
squash each turn into a note while it is still at the tail, batch heavier squashes into idle time (while a reply is
spoken, or while System 1 runs routine steps), reply with thinking off and think in a second cycle after speaking, and
on a barge-in truncate at the last word played and append an interruption marker. The voice system is measured by speaker
recognition, word error rate, a personal vocabulary learned from the user's corrections, and a classifier for a real
interruption versus thinking aloud. End of turn is a decision too: a small decider asks whether
the turn is complete, waits if not, falls back to answering after a silence, and learns each speaker's pauses from
the times it cut them off. The layout itself (a StreamingLLM window with a large persistent head,
how often to squash) is a set of toggles tested on the user's Qwen model for speed and forgetting, the judge deciding. System 2's choices become cases
System 1 learns; a learned policy is provisional until the judge passes it. Drafted in
[context-squashing.md](context-squashing.md) [P].
