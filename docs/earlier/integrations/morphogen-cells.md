# Morphogen cells (first trial, 2026-12-06)

This harness's rules for Morphogen are in `catalog-info.yaml` at the repository root (plan §5: Morphogen is the judge
only). This page covers what the operator keeps outside the repository and what the first trial showed.

## Cell `doclabel-skill`

- **What may change:** `skills/doclabel/**` only (the wording, the gate, the observer, the calibration). Everything
  else is denied, including the runner, the evaluator, the scorer and the tests.
- **Workload** (`scripts/morphogen/doclabel_run.py`): System 1 alone labels every candidate span of the corpus in
  `MORPHOGEN_INPUTS`. It runs with an empty gold file, so the run never holds gold. It prints one JSON line per span.
- **Scorer** (`scripts/morphogen/doclabel_score.py`): runs from the base and uses only the standard library. It
  applies the published matching rule (doclabel-format.md §2); a test pins it to the environment's own rule. It
  scores against `MORPHOGEN_PRIVATE` (`gold.jsonl` and `cases.json` for one split), per case, grouped by document.
- **Better:**
  - primary: `held` lower, at least 0.01 absolute;
  - constraint: `wrong` may not rise by more than 0.005.

  In words: fewer spans for a person or System 2, with no more wrong answers.
- **Rounds:** 1, up to 2. The decision model is deterministic, so the test runs across documents (per case). This
  needs Morphogen's per-case verdicts, which are on its branch `verdicts-across-cases` (f1a9cc5) and not merged at the
  time of the trial.

## The operator's files (never committed)

`morphogen.local.yaml` at the root of the judge's checkout (git-ignored):

```yaml
cells:
  doclabel-skill: {private: /outside/pet/test, search: /outside/pet/dev, inputs: /outside/pet/corpus}
env: {file: /outside/run.env, pass: [CASCODE_PYTHON, CASCODE_DECIDER_URL], public: [CASCODE_PYTHON, CASCODE_DECIDER_URL]}
```

Later cells (2026-12-08, docs/integrations/morphogen-live-monitor.md): `cascode-harness` (offline BabyAI; inputs
`seeds.json` 0-59, private `cases.json` seeds 0-39, search 40-59) and `tau2-retail-skill` (live; inputs `seeds.json`,
private and search `cases.json` of task seeds; `CASCODE_S2_MODEL` and the NIM key in `run.env`, and
`CASCODE_TAU2_PYTHON` exported in the shell that runs the judge, for the scorer).

- `inputs/`: `corpus.jsonl` (both splits, in document order) and `ontology.json`.
- `private/` and `search/`: one split each, test and dev. Each holds `gold.jsonl` and `cases.json` (the case ids
  `<doc_id>#<candidate id>` of that split). Verdicts score against private; probes and optimizers score against
  search.
- `run.env`: `CASCODE_PYTHON` (this repository's venv interpreter) and `CASCODE_DECIDER_URL`.

## Trial on 2026-12-06

Setup:
- a throwaway clone of the working tree, committed there, so nothing was committed in the real repository;
- Morphogen at f1a9cc5, extracted clean;
- the made-up sample, split by document: `made-up-01` as search, `made-up-02` as private (12 cases).

Results:
- **status / structure check:** ready. It asked for `morphogen.local.yaml` in `.gitignore`, which is now there.
- **measure (base):** held 0, wrong 0, right 1.0 on the private document. Each run takes about 37 s.
- **Candidate A, write gate 0.7 → 0.95:** verdict fail. `held` went 0 → 0.33 per case (12 cases, 1 group). Correct.
- **Candidate B, an edit to the scorer:** refused before running: "outside what the cell may change". Correct.
- **The evidence log verifies.**

Found in Morphogen (reported to it):
1. **The last JSON line is always dropped.** `judge._result` deletes the run's last JSON line even when a plain line
   follows it, although its README says ending on a closing line protects it. The first measure lost one case
   ("saw 11 of 12"). Workaround here: the workload ends on `{"spans": n}`.
2. **The scorer does not get the operator's `env` values** under `sandbox: none` (`judge._score` runs it without
   `served`). So the scorer here is standard-library-only and runs with plain `python3`. That is arguably right for
   judge code, but it is not documented.

## What is not integrated yet, and why

- **`metered.*` System 2 calls (the headline).** Morphogen meters only through a container runner joined to the
  gateway container. The bifrost gateway is a podman container (`mapkit-gateway-mind`), so that part fits. Three
  pieces are missing:
  - **an image with this harness's dependencies** (Python 3.12, MiniGrid);
  - **a way for a containerised run to reach the decision model on the host GPU.** It is neither a fresh per-run
    service nor the gateway; this is asked of Morphogen as "a standing host service";
  - **a meter for bifrost:** drafted and verified on 2026-12-06, `scripts/morphogen/bifrost_meter.py` (harness-spec M9
    step 3 item 15). Each run gets a fresh virtual key; the meter counts by key, then deletes it. The harness routes
    through the gateway when `MORPHOGEN_GATEWAY` is set (`cascode/gateway.py`). What remains: a gateway on a bridge
    network that reaches the host's decision server (mapkit's is on host networking), and an image.
- **System 2 on the Claude plan can be metered after all:** bifrost's `anthropic_passthrough` forwards the plan
  login, and the call is logged under the run's key (verified 2026-12-06). §5a gap 1 is closed for Claude Code,
  provided the token is passed to the run.
- **BabyAI cells** wait on a System 1 backend that passes admission (plan §2b). Flash is disqualified there.

## Morphogen's reply (same day)

- **Finding 1 is a bug.** It is fixed on Morphogen's branch `closing-line-kept`, with a pull request to follow. Our
  workaround keeps working after the fix.
- **Finding 2 is intended, and is now documented.** The scorer is the judge's code. It gets the judge's own
  environment plus `MORPHOGEN_PRIVATE`, and never the run's `pass` values, in any sandbox. So: an absolute interpreter
  in `score`, or stdlib-only as here.
- **`sandbox: none` verdicts are practice only.** The candidate can read the private path; a path written in plain
  text is refused, an obfuscated one is not. Admit changes only from Podman runs.
- **The way into Podman needs no Morphogen change.** Route System 1's calls through bifrost as well, and meter only
  the System 2 model. Pin and log the llama-server weights and settings ourselves: the judge records only bifrost's
  image id. Forward only the routes the cell needs, because the candidate can reach whatever bifrost forwards.
  [U: whether bifrost can forward a non-OpenAI route such as `/v1/systemone` is unchecked.] A "standing endpoint"
  setting is noted for the owner, behind red-team tests.
- **One document can never pass.** The test runs across groups, and one group gives at most one win. A real verdict
  needs several documents, and PET's 17 test documents are the first real set.

## Morphogen changes, 2026-12-06 (PR #125 merged, 0.10.0)

- **A scorer whose score is the same every round must print `per_case`, or the candidate cannot pass on that
  metric.** Ours already does: `doclabel_score.py` prints `per_case` grouped by document. The sign test across groups
  needs at least 7 groups at α 0.01. PET test has 17 documents; the made-up sample has 1, so it is practice only.
- **Verdicts are limited per held-out set, 5 by default.** PET test is a fixed set, so we keep the limit. Set
  `verdicts: 0` beside `private` only for freshly generated sets, such as new BabyAI seeds.
