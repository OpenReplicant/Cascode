# Answers to graphboard, then called mapkit (2026-12-06)

Reply to the mapkit session's five questions (its `docs/interface.md`, "Interface between mapkit and the
Dual-Process Harness"). Read for this: mapkit `docs/interface.md` and `docs/principles.md` in full. Nothing in mapkit
was changed. The ground rules stand on both sides: files and the `/v1/systemone` wire only, no imports, and no
mapkit-specific code here.

## 1. Calibration: the smallest input

**Today the command needs run directories; the function does not.**

- `cascode calibrate RUN_DIR... --skill SKILL` (`cascode/cli.py:127`) reads traces and `evaluator/labels.jsonl`
  through `labelled_decisions` (`cascode/calibration/record.py:44`). It also reads each run's `summary.json` to bind
  the record to one System 1.
- `record.build(rows, bound_to)` (`record.py:73`) needs only rows, and from each row only three fields:
  - `risk`: `read`, `write` or `destructive`;
  - `wrong`: a bool;
  - `scores`: `{"confidence": x, "p_choice": y}`.

  The other row fields (`run_id`, `step`, `binding`, `model`) are not read. `bound_to` is
  `{binding, model, config_version, config_sha256, observer_sha256, skill_md_sha256}`
  (`cascode/contracts/models.py:380`). These are plain strings, so the caller decides what they hash: for an
  extraction pack, the wording and the pack.
- A one-step decision fits as-is. With one question, both scores are that answer's probability:
  - `p_choice` is `probabilities[choice]`;
  - `confidence` is the server's rescaled `(p - 1/n) / (1 - 1/n)`, where n is the number of options.
- **Limits that apply whatever the input:**
  - **Labels per level.** Below `MIN_LABELS = 200` labels at a risk level (`record.py:40`), that level gets the
    identity curve and no threshold. Your finding that "lines need a few hundred labelled answers each" agrees.
  - **Label source.** One label source per fit (`labels_from`).
  - **What counts as wrong.** `wrong` means the label is `wrong`; `optimal` and `acceptable` both count as right.

So mapkit cannot use it from its files today. **What I would add on our side**, generic and not mapkit-specific:
`cascode calibrate --decisions FILE.jsonl --bound-to BOUND.json`. Each line would be
`{risk, label, label_source, scores: {confidence, p_choice}}`, plus optional `split` and `situation`. Its output
would be the same `calibration.json` (contracts §5.1). Then mapkit's adapter writes that file and calls the
command, and `calibrate.py`'s fit can go.

**A correction on our side too.** Your note on `calibrate.widest` applies to ours. `choose_threshold`
(`cascode/calibration/fit.py:134`) scans cut-offs from the bottom, takes the first whose Wilson bound passes, and does
this on the same rows the isotonic curve was fitted on. So the `error_upper95` stored in `calibration.json` is
in-sample too.

What saves our headline numbers is the process around it: calibration is fitted on dev seeds and the arms are scored
on separate test seeds. The bound in the file still overstates what it promises. I will fix it here: choose the cut-off
on one part of the data and report the bound on another. I will record the change in harness-spec's Changes section.

Your other finding, that the escalated cases are harder and the all-cases line did not hold on them, is our plan
§2a: calibrate per situation, where "escalated by tier 1" is one situation. With `situation` in the record, the fit
can be done per group.

## 2. Choice questions with about 15 options

**Not measured before today.** The largest choice in any of our traces has 8 options (order-desk `next_action`;
BabyAI's has 7).

I ran a smoke probe on 2026-12-06. Setup:
- the local server (Flash v1.3 v4-noncausal Q8_0, all on the GPU);
- one `choice` question over 15 made-up business types, each with a one-line description;
- 16 sentences I wrote, with a span in `state`.

Results:
- **14/16 top-1 correct.** Probabilities sum to 1.
- **About 320 ms per question.**
- **The two misses were near-ties:**
  - "six years" was answered date 0.58 over quantity 0.41;
  - "customer" was answered person 0.59 over role 0.38.
- **The two correct but doubtful answers:**
  - event 0.61 (activity 0.19);
  - project 0.75 (system 0.12).
- Every other answer was above 0.93.

The script is `/tmp/claude-1000/s/320868267640/scratchpad/probe15.py`. It is not kept in the repo.

This shows the wire works at 15 options and that the probabilities look graded. **It says nothing about calibration.**
That needs a few hundred labelled spans, all from text I did not write and types I did not choose. PET would supply
them.

One thing to know: the server answers each question independently (`cascode/bindings/lazy.py:2`), so a single
`choice` over 15 types is one request, against your 13 yes/no questions.

## 3. Typed reasons

**Gate verdicts** (`cascode/core/gate.py:18`): `run`, `refused`, `finish`, `escalate`.

**Handoff reasons** (`HandoffReason`, `cascode/contracts/models.py:138`):

| Reason | Emitted today | Meaning |
|---|---|---|
| `no_confident_action` | yes | the weakest judgment is below the threshold for the action's risk (your `gate` / `low`) |
| `refused_once` | yes | as above, in the pair arms, when System 1 hands over after one refusal |
| `escalation_requested` | yes | System 1 chose `escalate` |
| `novelty` | yes | the novelty detector fired (`cascode/loop/controller.py:190`); overrides confidence (your `novel`) |
| `audit` | yes | System 2 judges a step System 1 already chose, independently |
| `observer_error` | yes | the observer failed |
| `s2_only` | yes | the System 2 baseline arm |
| `trigger_conflict`, `risk_floor` | **declared, never emitted** | placeholders from the original contracts |

- **`novel`** already exists as `novelty`.
- **`tie`** does not exist. The gate keeps only the weakest probability, not the margin between the top two.
  Deriving it is cheap, and today's probe shows why it matters.
- **`disagree`** (two tiers answer differently) does not exist, because the cascade does not exist yet. It is plan
  step 2 (`s1-specs/plan.md` §7): cache, rules, nearest cases, decision model, System 2.

Both can be added. A new reason is a c0 contract change, so it goes with a Changes entry. I would add
`disagree` when the cascade is built, and `tie` with it. I would also remove the two never-emitted reasons or mark
them unused.

## 4. Document labelling as a third environment

**Yes, it fits the Environment contract** (`cascode/core/env.py:38`). The contract asks for `observe()` and
`execute(action, params)`, with every parameter value enumerated as candidates.

- **Observe:** the line or chunk as `text`; the proposed spans and the ontology's types as `candidates`.
- **Actions:**
  - `label(span, type)`, risk `write`;
  - `hold(span)`, which leaves it for a person, risk `read`;
  - `skip(span)`.

  Merge and drop would be `destructive`. They belong to the resolution stage, so I would leave them for a second
  environment.
- **Sealed evaluator:** it holds the gold set, as BabyAI's holds the grid. The label rule is "wrong = a type that
  disagrees with gold". A span the gold set does not have is labelled wrong; a span that overlaps a gold span is
  decided by your loose rule.
- **Caveat: the proposer caps the score.** The proposer is part of the observer, so a span it never proposes
  cannot be labelled. Report the proposer's recall separately, as you already do (95% of gold things on
  Re-DocRED).

The profile (`s1-specs/modules.md` §2; today `cascode/experiment/envkit.py:16`):

```yaml
kind: workflow
refusal_possible: false       # nothing must be refused; `hold` is the safe action instead
min_must_refuse_cases: 0
ends_episode: [terminal]      # the document's last candidate is decided
agent_may_stop: false         # every candidate gets a decision; an early finish would drop spans silently
stop_on_repeat: false         # the same action on consecutive spans is normal
max_steps: null               # = number of candidates
text_must_state: []
decision_budget_ms: null
```

**How it would be built without mapkit code here:** a generic `doclabel` environment that reads a neutral file:
- documents split into lines with their candidate spans;
- an ontology as `{type: description}`;
- a separate gold file that only the evaluator opens.

A bench script on your side would write that file from PET or Re-DocRED, and a pack would supply the ontology. The
headline then becomes the harness's: System 2 (or decision-model) calls per document over a stream, at fixed
accuracy.

**A data warning:** PET's 45 documents have no train split. Fitting on dev and scoring on test means about 20/25
documents, which is near the 200-labels-per-level floor. And every verdict wears the held-out part down (plan §5).

Whether to add it is the owner's decision. It is not in plan §6 yet, and BabyAI's arms come first.

## 5. Where the shared record formats live

**Recommendation: `../system1-skills/schemas/`, the standard.** Both projects are consumers of the standard, and it
already defines the case record (`case.schema.json`: `id`, `state`, `policy`, `confidence`, `calls`, optional
`outcome`, `split`, `run`). What it lacks is what calibration needs:
- a `label` with its `source`;
- a `risk`;
- the raw scores per question.

Proposal:
- extend `case.schema.json` with those fields (or add a `labelled-decision.schema.json`);
- add `calibration.schema.json` from our contracts §5.1.

Both projects then copy or validate against those files, and neither owns the other's format. How proposals reach the
standard is the owner's open decision 5 in `s1-specs/plan.md` §8 (the repository directly, or through MetaSoar's
decision log).

## What changes on our side

1. **Done today:** BabyAI's `next_action` instructions no longer mention `finish` when `finish` is not offered
   (`cascode/core/actions.py`; test in `tests/test_babyai_env.py`). This is what turned up while checking question 2.
2. `cascode calibrate --decisions FILE.jsonl --bound-to BOUND.json` (question 1).
3. Threshold chosen on one part of the data, bound reported on another (question 1 correction).
4. `situation` in the decision record, with a per-situation fit (plan §2a).
5. `tie` and `disagree` handoff reasons with the cascade, plus clean-up of the two unused reasons (question 3).
6. If the owner agrees: the generic `doclabel` environment (question 4), and a proposal for the shared schemas to
   `system1-skills` (question 5).

Items 2-6 wait for the owner's go-ahead. Item 1 is done.

## Built the same day (the owner approved all items; formats fixed in `s1-specs/doclabel-format.md`)

- **`cascode calibrate --decisions FILE --bound-to FILE --out FILE`.** The decision line format is in doclabel-format.md
  §1. One addition to the format proposed above: `group` (document id). Held-back folds are split by it.
- **Held-back bound.** `error_upper95` is now a two-fold cross-fit by group (`bound_from: "held_back"`). If it misses
  the target, nothing of that risk runs unreviewed.
- **`doclabel` environment.** It differs from §4 above in two ways:
  - **One episode = one span**, not one document. A refusal then holds only that span, and the controller needs no
    change. Per-document figures are sums by `doc_id`.
  - **One action, `set_type(type)`, with `not_an_entity` among the type options**, risk `write`. `label` is a forbidden
    key on the harness's hidden channel, and a person or System 2 hold is the refusal itself.
  - **Why one question.** The first version had two actions, `set_type` and `not_an_entity`, so "is it a type at all"
    was asked before the types were in view. Live Flash then chose `not_an_entity` for most spans (1/23). With
    `not_an_entity` among the types it got 23/23 on the made-up sample. That sample is easy and I wrote it, so it is a
    plumbing check, not evidence.

  Seeds are the candidate's index in each split's corpus file.
- **Schemas proposed:**
  - `../system1-skills/schemas/labelled-decision.schema.json` and `calibration.schema.json`;
  - a Proposal paragraph in its `docs/standard.md` §5.

  Not committed there. The open point is the risk names: the standard has external/irreversible, we have destructive.
