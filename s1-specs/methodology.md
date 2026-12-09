# Working with decision models: methods (draft, 2026-12-07)

Decision models (pplx-decider Flash v1.3 and the rest of the System One category) do not write text. Given a state
and typed questions, they return probabilities: a `choice` over named options, or a `noul` (yes/no). That makes them
fast (about 0.5 s locally), cheap and measurable. It also means the craft is different from prompting a chat model:
**you do not ask for an answer, you design a decision, measure it and gate it.** Few people know this way of
working yet, so this document names the methods. The first part is the workflow of decision models themselves; the
second is what the harness and the skills standard add around them.

Each method gives **when** to use it, **how**, the **evidence** so far (harness-spec items), **where it lives in a
skill** (skill-spec), and its **status**: [built], [measured], [P] proposed.

## Part A. The decision-model workflow

### A1. Frame the decision
- **When:** a choice recurs with the same shape: route, label, approve, pick the next move.
- **How:** one action per kind of change. Each parameter is a choice, a flag or a level over a finite set. Give each
  action a risk (`read`, `write`, `destructive`). Split compound decisions ("approve and route") into two.
  Instructions say what each option means, with its boundary cases, as for a careful newcomer.
- **Evidence:** a well-framed order desk lets the local Flash v1.3 score 100/100 (M4). Badly framed actions are
  where the errors come from.
- **In a skill:** `system1/config.yaml` (actions, params, risk); `new_skill` writes it from a conversation.
- **Status:** [built]

### A2. Resolve the options when none are fixed
- **When:** the task looks open: which page to click, which tool call to make, what to reply. A decision model cannot
  invent an option, so the agent must notice that the set is open and close it.
- **How:**
  1. *Detect:* a decision with no enumerable options, or an option set that keeps missing the right answer (people
     correct to options that are not in the list).
  2. *Propose:* System 2, or the environment, lists the candidates for this state (links on the page, tools that
     apply, reply templates).
  3. *Select:* the decision model chooses among them, and the gate applies as usual. "None of these" is always an
     option, and it hands off.
  4. *Compile:* candidates that recur become a fixed option set in the skill, with trust. One-off candidates stay
     proposals.
- **Evidence:** none yet. This is the discrete-action limit noted in harness-spec "Note on scope (2026-12-03)", and
  it applies to OpenEnv's browser environments (modules.md §10).
- **In a skill:** `system1/options.yaml` [P]: learned option sets, each with its source and trust.
- **Status:** [P]. This is the next method to build, so that skills stop being limited to closed decisions.

### A3. Choose the question form
- **When:** always. The same decision can be asked as one `choice` or as one `noul` per option.
- **How:**
  - Ask the form that measures best on held-back outcomes.
  - Ask only what the gate will read (lazy questions: the action first, then that action's parameters).
- **Evidence:**
  - on PET, three yes/no questions beat a single choice by about 5 points (item 19);
  - lazy questions change no answer and save calls (`bindings/lazy.py`).
- **In a skill:** `manifest.yaml` `decision.question_types`; the question layout comes from `config.yaml`.
- **Status:** [built] [measured]

### A4. Classify the input (situations)
- **When:** errors cluster: the model is reliable on some kinds of input and not on others.
- **How:**
  - Split inputs into situations from observer fields (a rule: cheap, model-independent) or learned (a classifier).
  - Measure accuracy per situation. Calibrate and gate per situation once each has enough outcomes.
- **Evidence:**
  - errors do cluster by situation (plan §2a);
  - on PET, per-situation calibration did not open the gate: too few outcomes per situation (item 18). The method
    needs volume.
- **In a skill:** `observer.py` fields and `triggers.yaml`; situations are named in outcomes (`situation`).
- **Status:** [built] [measured, mixed]

### A5. Generate questions (System 2 writes them, the decision model answers them)
- **When:** the cheap tier is stuck on the same confusions and lacks information it could read from the input.
- **How:**
  1. Show System 2 the cheap tier's mistakes and some of its right answers, with outcomes. This happens in the
     generator role, between episodes.
  2. System 2 writes yes/no questions about meaning in context, each saying which option a "yes" points to.
  3. The decision model answers them for every input.
  4. A small head (or the gate) uses the answers.
  5. Keep a question by its measured information on held-back outcomes, not by its author's claim. Revise once with
     that measurement.
- **Evidence:** on PET (item 32):
  - 2 System 2 calls in total;
  - 9 questions;
  - test accuracy 0.718 → 0.766 (77 fixed, 32 broken);
  - about a third fewer handoffs to a person at the same accuracy;
  - questions kept their AUROC on documents the writer never saw.
- **In a skill:** `system1/questions.yaml` [P, skill-spec §10.1].
- **Status:** [measured]. Not yet wired into a skill's run-time loop.

### A6. Calibrate with a held-back bound
- **When:** before letting the cheap tier act on its own at any risk level.
- **How:**
  - Fit an isotonic curve from score to P(right) on labelled outcomes, by one label source.
  - Choose the threshold per risk level against its error budget (ε: read 0.10, write 0.03, destructive 0.005).
  - Accept the threshold only if the 95% Wilson bound, held back by group (document, episode), stays within ε.
    Otherwise the gate is NEVER (1.01) and everything hands off.
- **Evidence:**
  - a zero-error bound needs about 124 straight right answers at 3%;
  - PET's dev → test shift broke a 10% gate (14.1% wrong on test, item 20). A refit is evidence about the data it
    was fitted on, not proof for new data.
- **In a skill:** `system1/calibration.json`, bound to the model, config and observer hashes; `ledger.jsonl`.
- **Status:** [built]. Shift detection is open.

## Part B. What the harness and the standard add

### B1. Gate by risk, and hand off: System 2, then a person
- **How:**
  - Below the calibrated threshold the decision goes to System 2, a larger model with the skill's SKILL.md.
  - If System 2 cannot answer validly (one repair turn), or the skill says so, it goes to a person.
  - A handoff to a person is a normal outcome, like a newcomer asking for help. Report it as a curve (share sent to
    a person against accuracy), not as a failure.
- **Evidence:** on PET, System 2 alone (0.658) is worse than System 1 (0.676; item 29). The person is the
  dependable last tier, and System 2 is not an oracle.
- **Status:** [built] (`serve`, `mcp`: `held` says to ask the person).

### B2. Learn from outcomes
- **How:**
  - Every decision gets an id. Whatever later shows what was right is recorded against it, with its source:
    `human`, `oracle`, `s2_audit` or `replay`.
  - Fit on one source at a time.
  - Outcomes never reach a decision prompt.
- **Status:** [built] (`/v1/s1/outcome`, `record_outcome`, `refit`).

### B3. System 2 writes artifacts, not answers
- **How:** System 2's job is to make future decisions cheaper:
  - questions (A5);
  - option sets (A2);
  - rules, guards, word lists;
  - clarified instructions;
  - prototypes and training pairs.

  Give it feedback on its own artifacts (scores and counterexamples on the evidence it may see) before judging.
- **Evidence:**
  - without feedback, its rule claims ran 44 points above what the rules achieved, and none were usable;
  - with feedback it withdrew them (item 30). Rules over fields the classifier already had added nothing;
  - questions that add information did (A5).
- **Status:** [measured] (plan §2e).

### B3a. Generator tasks, each with its own executor [P]
- **Idea (the user, 2026-12-07):** "write a question for System 1" is one task among many. Each kind of
  improvement is a declared **task** with an input (the evidence it may see), an output kind, and a check. Each task
  is bound to the **executor** competent for it, instead of assuming one LLM does everything.
- **Tasks, by what they produce:**

  | Task | Output | Executor that fits |
  |---|---|---|
  | write questions | `questions.yaml` entries | an LLM |
  | resolve options | an option set (A2) | an LLM, or retrieval over labelled cases (AdaMenu) |
  | write an observer | `observer.py` feeding the fast loop: parsing, OCR, a vision or audio pipeline, sensors | a coding agent; a vision model behind it |
  | write a harness component | a rule, a guard, a state or world-model program (JevRSI's kinds), a binding | a coding agent, run in the sandbox |
  | clarify instructions | a `config.yaml` diff | an LLM |
  | train | a small head, or a fine-tuned decider | a training job |
  | label | outcomes | a person (the same "ask an adult") |
- **Same contract for all:** the output is an artifact with trust (B4). Morphogen judges it on cases its executor
  never saw (B5). An executor's record per task kind becomes its trust, so the choice of executor is learned the same
  way as everything else.
- **In a skill:** `system1/tasks.yaml` [P]: `{task, output_kind, evidence, executor, check}`. The executor is named
  by role (`llm`, `coder`, `vision`, `trainer`, `person`) and resolved by the host, so the skill stays portable.
- **Status:** [P]. Questions (A5) are the one task measured so far.

### B4. Graded trust, not admission
- **How:**
  - Each artifact keeps a posterior over its outcomes where it applies.
  - Per decision, the most trusted applicable source wins on calibrated P(right). Guards lower the trust of what
    they cover.
  - Below threshold, hand off.
  - Admission is just trust above a risk threshold.
- **Evidence:** the 38 rules that pass/fail admission rejected entirely still lifted accuracy 0.718 → 0.725
  (item 31; small).
- **Status:** [measured]. Not in the gate yet. `system1/artifacts.jsonl` [P, skill-spec §10.2].

### B5. Judge changes on cases the author never saw
- **How:**
  - A change to a skill (new questions, instructions, option sets, a refit) is a Morphogen cell. Its `better`: the
    System 2 call rate at no detected loss of success, reported per case across at least 7 groups.
  - The generator never grades its own output.
  - Verdicts count as evidence only when the judge runs as a user the agent cannot reach.
- **Status:** [built] (meter, cells); Morphogen pinned at 7447696.

### B6. Grow skills from a conversation
- **How:**
  - An agent that starts blank notices a recurring decision and writes a skill (A1). It decides through it, asks
    the person when the decision is held, records their answers (B2) and refits (A6).
  - Later it asks System 2 for artifacts (B3) and submits changes to the judge (B5).
- **Status:** [built] (`cascode mcp`, the `system1-skills` Agent Skill, Substrate `scripts/start.sh`).

## Relation to the Hitchhiker's Guide (arXiv 2610.33775, §17)
Its checklist covers **deploying** a fixed decision: calibration, monitoring, shift, IIA, adversarial input,
throughput. This document covers **designing and improving** one: framing, option resolution, question generation,
situations, the person, graded trust, generator tasks and judging. The two overlap on calibration and IIA (A2, A3,
A6). Read both. Two of its findings apply to A2: options affect each other (IIA, §9.8), so a resolved option set
must be pinned once compiled, or scored with independent noul questions.

## Anti-patterns we hit
- **Prompting a decision model like a chat model.** It answers questions, not prompts. The craft is in framing
  (A1, A3) and in the questions (A5).
- **Trusting the larger model as an oracle** (B1, item 29).
- **Learning from mistakes alone.** A pattern among errors looked general to System 2 and was not (item 30). Always
  show it right answers too, and score its claims.
- **A pass/fail gate on artifacts.** It throws away graded evidence (B4).
- **Calibrating on dev and believing it on new data** (A6, item 20).
- **Closing an open decision by force:** making a model choose from a list that does not hold the answer. Resolve
  the options first (A2).
