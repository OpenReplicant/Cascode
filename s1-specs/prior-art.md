# Prior art (searched 2026-12-07; abstracts and listings only, except the two read in full below)

A literature on decision models ("System One models") formed between September and November 2026. Several papers
overlap with this harness. **Read the full text of the starred ones before claiming novelty for anything.**

## The decision-model literature (2026)

| Paper | What it covers | Overlap with us |
|---|---|---|
| ★ **Think Once, Act Fast: JevRSI** (Lai, Li, Liu; mirror dated 2026-11-18, likely arXiv 2611.22432) | A fast System 1 with System 2 reasoning, and recursive harness improvement that turns LLM reasoning into decision support. "System-2 interventions decline as the harness evolves." | **Our headline curve** (plan §2). Whatever is new here must be in the *how*: questions, trust, the person, the standard |
| ★ **JevAgentHarness** (Zhu et al., arXiv 2610.21412) | Fits a threshold per choice on the agent's own trajectories, hands off to the LLM below it, and trains a 4B decision model on post-mistake states with Jev's labels. Without a fitted threshold, delegation cost 19 points | Calibrated per-decision gate, System 2 below it, distillation |
| **Fast Models, Slow Evidence** (Li, arXiv 2610.02267) | Paired, self-audited evaluation of Laya against Jev at 11 agent decision points: option-order sensitivity; gate savings smaller than naive accounting suggests | Evaluation discipline; costs of gating |
| **Reading Right, Acting Wrong** (Li, Krishnan, Padman, arXiv 2610.18579) | Most wrong actions follow a correct reading of the state; errors cluster on the same states across systems | Supports situations (methodology A4) and decomposed questions (A5) |
| **AdaMenu** (Yan et al., arXiv 2611.19005) | Builds a small candidate menu from retrieved labelled examples, one decision-model call; beats beam search by 16.6 to 34.3 points | **Option resolution (A2)**, retrieval-based |
| **JevCascade** (arXiv 2610.07716) | Readout stability and compute allocation; menu curation matters more than label count | A2, A3 |
| **Decision gates benchmark** (Rafe, Das, arXiv 2610.00346 v2) | Decision models against trained classifiers and LLMs; trained classifiers lead with labels; a trained first stage escalating to Jev matched at 0.43 of the cost | Already in plan §4 (via MetaSoar) |
| **Narrow Decision Models** (arXiv 2610.25553) | A System One model per organisation; suggests decomposing broad judgments into atomic questions combined in code | Closest hint of A5, but the questions are written by hand |
| **TypedBench** (arXiv 2610.11392) | Calibration, framing sensitivity and cost in typed decision models | A3, A6 |
| **The Hitchhiker's Guide to System 1 Models** (Roitman, arXiv 2610.33775) | A practitioner survey: five model families, more than 70 reproductions, a checklist, System 1 + System 2 cascades | **A methods guide already exists**; check its checklist against methodology.md |
| SOMA (arXiv 2610.26793), System Switch (2610.09683), Loop-Triggered Routing (2611.25363), Thinking Fast Anywhere (2611.23751), SO-Arena (2611.15777), System1-Arena (2610.21244) | Monitoring, when to switch to System 2, routing, benchmarks | Gate and handoff design (B1) |

## Read in full (2026-12-07)

**JevRSI**, "Think Once, Act Fast" (Lai, Li, Liu; arXiv 2611.22432 v3, HTML read through Appendix D; code
github.com/usail-hkust/JevRSI, not read):
- **What System 2 writes:** three module kinds in a shared library: `proc` (text: state → recommended action),
  `state` (Python: a state-memory update program), `wm` (Python: a one-step world model). Each has metadata
  (applicability, goals, usage and success counts). **It does not write the decision model's questions:** System 1
  always gets a framework-built choice question over candidate actions (App. D.1). No option sets, no training data;
  weights stay fixed.
- **Acceptance:** programmatic pass/fail. A state program must compile and replay; a world model needs at least 50%
  checkable predictions at 60% accuracy, and a revision may lose at most 2 points on replay. Per-module utility
  (success fraction) ranks retrieval only. A module that fails 3 episodes in a row is benched until revised. **No
  held-out gate**, and the LLM judge is not shown to be separate from the developer.
- **Gate:** none at run time. System 1 always acts (argmax). η = 0.5 only queues low-confidence steps for
  asynchronous review by System 2. **No calibration, no risk levels, no person.**
- **Results:** ALFWorld, BabyAI, TextCraft. StartLux-27B on BabyAI 36% → 65% (ID), against GPT-6.1 Sol at 100%.
  System 2 triggers fall between training halves (ALFWorld 22 → 3, BabyAI 126 → 75). On TextCraft about $0.36
  against $5.38. Section 4.3 and Table 2 disagree on one TextCraft number.
- **No portable skill format.**
- **For us:** the falling-call-rate claim is theirs, so cite it. BabyAI is shared ground: our M9 runs make a direct
  comparison possible. Our differences: calibrated, risk-gated System 1 with handoff; a person as a tier; questions
  as an artifact; graded trust instead of pass/fail; a judge kept apart from the generator; a portable standard.

**The Hitchhiker's Guide to System 1 Models** (Roitman, arXiv 2610.33775 v2; PDF pages read: contents, §9.3-9.8,
§10.3-10.6, §12, §13, §16, §17, §18; the rest only through the HTML up to §8):
- **Question form:** Choice, Score, Noul. "Frame it as one of the three before reaching for an LLM" (§6.1.2).
  Open-ended values go to extraction models (§8). **No LLM-written questions anywhere I read.** System 2 → System 1
  transfer appears only as distillation into a classifier's weights (§10.5).
- **Calibration:** temperature, Platt, isotonic; few-shot recalibration with about 50 to 200 labels (§9.6); a
  rolling ECE monitor (§17.2); label-shift correction (§16.2, Eq. 70). **No binomial bounds, no per-risk error
  budgets.**
- **Probability contracts** (§9.7, citing Chen and Li [175]): a machine-readable statement of the calibration a model
  guarantees, over which population, how often it is verified, and the fallback when violated. **This is close to our
  `calibration.json` bound to hashes. Cite it and compare.**
- **IIA violations** (§9.8, Rajput et al. [177]): adding a decoy option shifts other options' scores by 3 to 12%. This
  matters directly for option resolution (methodology A2). The guide's fix is to pin the option set, or score each
  option with an independent Noul. That is our A3 finding from the other side.
- **Cascades** (§13): confidence routing with three zones, the lowest being "ESCALATE_TO_HUMAN" (Listing 15). The
  warnings: below 60% System 1 accuracy a cascade won't help, and correlated errors ("96% of LLM verdicts repeated
  Jev's confident wrong answers", [112]) cap the gain, so use a different family or a person. **Supports B1:
  System 2 is not an oracle.**
- **Agent loops** (§12): System 1 at route, safety and verify points. Skills appear as a CoALA component, and System
  1 does skill selection; there is no skill format. §16.3 calls for a formal **standardized decision interface**: the
  community "lacks a formal specification" beyond Choice/Score/Noul and `/v1/systemone`.
- **Checklist** (§17): 10 pitfalls (System 1 for reasoning; uncalibrated confidence; shift; correlated errors;
  adversarial input; over-engineering; IIA; extraction against decision; local-first; not training your own) and 9
  deployment items (quantize, batch, parallel sampler, truncate, cache, export, monitor, test IIA, local-first).
  **Methodology.md does not duplicate it.** The guide is about deploying a fixed decision; ours is about designing and
  improving it (option resolution, question generation, situations, graded trust, the person, judging). It overlaps
  on calibration, IIA and cascades, where we cite it.

## Earlier work the harness rests on

| Work | Overlap |
|---|---|
| **Cache & Distil** (Ramírez et al., Findings of ACL 2024, arXiv 2310.13561) | A local student trained online on an LLM's outputs, with a deferral policy treated as active learning ("neural caching") |
| **Cascaded LMs for human-AI decision-making** (Fanconi, van der Schaar, NeurIPS 2025, arXiv 2506.11887) | **Base model → large model → human expert**, with calibrated deferral and abstention and thresholds updated online from human feedback. Our B1, closely |
| Online Cascade Learning (arXiv 2402.04513); To Defer or Not to Defer (arXiv 2610.15128) | Online deferral, delayed human feedback |
| **QA-Emb** (Benara et al., NeurIPS 2024, arXiv 2405.16714), and arXiv 2410.03435 | **Features as LLM answers to yes/no questions, with the questions generated by an LLM**, answered by a cheaper model in the follow-up. The mechanism of A5, before decision models existed |
| LLM-written labelling functions: ScriptoriumWS (arXiv 2502.12366), arXiv 2311.00739, 2402.01867, 2501.07727 | System 2 writing rules whose accuracy is then estimated (B3, B4); generated functions have lower precision |
| **SOFAI** (Ganapini et al., arXiv 2110.01834; npj AI 2025) | Fast and slow solvers with a metacognitive arbiter; System 2's solutions improve the fast solver over time |
| Dual-process theory (Evans and Stanovich, default-interventionist; Thompson, feeling of rightness; De Neys, conflict detection) | What the gate implements, and where it departs (no conflict detection) |
| Skill acquisition (Fitts and Posner; ACT-R production compilation; Soar chunking) | Compiling deliberate work into fast skills |

## Self-adaptive systems and self-healing agents (searched 2026-12-08; snippets only, none read in full) [U]

MAPE-K (Monitor, Analyse, Plan, Execute over Knowledge) loops that already use a cascade from rules to a model.
The level here is the manager of an agent (Morphogen's Improver, `docs/integrations/morphogen-live-monitor.md`),
not the agent's steps.

| Work | Overlap |
|---|---|
| Self-adaptive LLM-based multi-agent systems (Nascimento, Alencar, Cowan, arXiv 2307.06187) | GPT-4 inside each agent's MAPE-K loop |
| LLM in MAPE-K vs LLM as the whole adaptive agent (KIT, publikationen.bibliothek.kit.edu/1000194592; title and year unchecked) | Replacing Analyse and Plan with an LLM, compared with an end-to-end agent |
| Surveys: GenAI for self-adaptive systems (arXiv 2512.04680); LLMs in self-adaptive systems (arXiv 2401.07534); LLM multi-agent microservice management (arXiv 2407.14402) | The field's map; human in the loop |
| **VIGIL** (arXiv 2512.07094, ICML 2026) | A separate supervisory runtime over a task agent; mostly deterministic, the LLM writes the repair diff; claims detection of new failure classes |
| **Real-time detection and repair** (arXiv 2608.02464) | Cheap per-step telemetry monitors instead of an LLM judge; roll back and rerun flagged runs (45% recovered vs 16% resampling, as reported) |
| **Self-healing data and AI pipelines** (arXiv 2608.01955) | **Known failures to deterministic rules, new ones to LLM agents**, with an approval stage: a hand-written cascade |
| ResonAct (arXiv 2609.34701) | Detection, diagnosis and policy-driven remediation at run time without changing the agents |
| **HarnessFix** (arXiv 2606.06324) | Failures in traces mapped to editable *harness* artifacts, repair operators per harness layer; traces lacking diagnostic fields as a failure class |
| AgentTether (arXiv 2607.06273) | Graph-guided root cause, online intervention, a repair memory; naming a fault is not repairing it |
| AgentFixer (arXiv 2603.29848), AgentRx (2602.02475), Sentry (2610.02994) | Rules plus LLM judge to classify and repair; failing-step attribution; when and how to intervene |
| Contract-based runtime monitoring (arXiv 2603.18096) | Allow, rewrite or block at action time: a runtime-verification gate |
| Failure taxonomies: MAST, TRAIL, AgentCompass (2509.14647), AdaMAST (2607.16387) | Signatures for a monitor; AdaMAST induces them per system |

**What they do not do, as far as the snippets show:** their routing from rules to a model is written by hand and
uncalibrated; nothing compiles a recurring model decision into a rule by itself; and repairs are trusted because
they ran, not judged on cases the repairer never saw. That is the gap item 6 below names. All of these need full
reads before the paper cites them.

## What looks new (after the two full reads; the others are still abstracts)

1. **System 2 writes the decision model's questions, kept by held-out information.** QA-Emb generates questions for
   features with an LLM answering them; Narrow Decision Models suggests hand-written atomic questions. We found no
   paper where System 2 writes typed questions *for a decision model*, measured per question on held-back outcomes
   and revised with feedback. JevRSI's System 2 writes procedures and programs, never questions; the Guide has none.
   Our evidence: harness-spec item 32.
2. **Graded trust over System 2's artifacts** in one currency with System 1's calibrated confidence, instead of
   admission. Weak supervision's label models are related; the per-decision competition is not something we found.
3. **A portable skill standard** (the Guide's §16.3 asks for a formal decision interface; probability contracts
   [175] are the nearest piece) carrying the decision's framing, questions, calibration (bound to model and
   observer hashes), options and trust, plus **generate and judge kept apart** (Morphogen).
4. **The person as a declared last tier inside the skill.** Fanconi and van der Schaar have the three tiers; the
   skill-level declaration and outcome loop are ours.

5. **Generator tasks with executors** (methodology B3): System 2's work as typed tasks (write questions, an option
   set, an observer, a harness component), each bound to an executor that can do it (an LLM, a coding agent, a
   vision pipeline, a person), all judged the same way. JevRSI has one LLM and three module kinds.

6. **The same cascade one level up, judged.** Self-healing agent runtimes route known failures to rules and new
   ones to a model, by hand. Here the manager's routing can compile itself the way a skill does (a diagnosis that
   recurs and is confirmed by verdicts becomes a rule), and every repair passes a deterministic judge on held-out
   cases (Morphogen). Proposed, not built (`docs/integrations/morphogen-live-monitor.md`).

**Is this just a router? (the user, 2026-12-08).** Partly, and the paper should say so: routing each request to the
cheapest capable model is established (RouteLLM, FrugalGPT, learning to defer, cascades). What is not a plain
router: the unit routed is one decision inside a skill, gated per risk level on calibrated confidence; the cheap
routes are compiled from the expensive route's own output (cache, rules, kNN, System 2's questions), so the pool
grows instead of being fixed; and a judge it cannot edit admits each new route. In one line: a router whose cheap
routes are compiled from its expensive one, behind a judge. **HarnessRouter** (harnessrouter.ai, Community
Edition Apache-2.0 as stated, licence files not read; its Unified Harness Protocol, OpenAI Responses-compatible)
routes whole tasks among 30 agent harnesses, with the caller choosing (`harness_id`); no learned or cost routing
on its open-source page. Not a competitor: a candidate interface for the System 2 executor slot (and for the
proxy CLAUDE.md lists under "Later"), behind our own interface.

**cascadeflow** (github.com/lemony-ai/cascadeflow; PyPI and npm; snippets only): "smart AI model cascading for
cost optimization" across agent frameworks. The closest product to the cascade; to read in full and distinguish
(fixed models, no compilation of cheap tiers, no judge, as far as the snippet shows).

**UHP, both directions (2026-12-08; README, licence, self-hosting guide and spec chapters on harnesses, serving
and sessions read; streaming and tasks not).** As a *client*, Cascode calls a UHP server (HarnessRouter or any
conformant one) as its System 2 executor, choosing `metadata.harness_id` and the model per decision. As a *server*
(later), Cascode is a "UHP facade" other products call like a harness; conformance classes Core, Extended, Full.
UHP has no router hook (the client chooses, spec §6) and, in the chapters read, no outcome or feedback endpoint:
a router that learns needs one (ours: `/v1/s1/outcome`).

Not new, and to be cited: the cascade with a calibrated gate, probability contracts (§9.7 of the Guide), IIA and the
pinned option set, the falling System 2 call rate (JevRSI), option menus
by retrieval (AdaMenu), human-in-the-loop deferral (Fanconi), questions as features (QA-Emb).
