# File formats for outside producers (fixed 2026-12-06)

These are the two file formats another project writes so this harness can use its data, without imports
either way. The first user is mapkit (PET, Re-DocRED). Both are generic, with nothing mapkit-specific. The schemas
proposed to the standard are in `../system1-skills/schemas/` (`labelled-decision.schema.json`,
`calibration.schema.json`). Where this page and a schema differ, the schema is the proposal and this page is what
the harness accepts today.

## 1. Labelled decisions → `cascode calibrate --decisions`

```
cascode calibrate --decisions decisions.jsonl --bound-to bound.json --out calibration.json [--source human] [--min-labels 200]
```

`decisions.jsonl`: JSON Lines, one decision per line.

| Field | Required | Type | Meaning |
|---|---|---|---|
| `risk` | yes | `read` \| `write` \| `destructive` | the risk of the action this decision would take; one curve and one threshold per level |
| `label` | yes | `optimal` \| `acceptable` \| `wrong` \| `unknown` | `wrong` is an error; `optimal` and `acceptable` both count as right; `unknown` is skipped |
| `label_source` | yes | `oracle` \| `replay` \| `human` \| `s2_audit` | who labelled it. One source per fit: a file with several sources needs `--source` |
| `scores.confidence` | yes | number 0-1 | the decision's raw score. For one `choice` question, the server's `confidence` (rescaled `(p - 1/n)/(1 - 1/n)`); for several questions behind one action, the lowest |
| `scores.p_choice` | no | number 0-1 | the chosen option's probability (`probabilities[choice]`); defaults to `confidence`. The fit keeps whichever of the two has the lower held-out calibration error |
| `scores.probabilities` | no | object, action → number 0-1 | the decider's probabilities for every option of the `next_action` question, as it returned them. With `correct` and `risks`, the fit may move the decision boundary (below) |
| `correct` | no | string | the action that was right. `cascode serve` writes it when an outcome gives `"correct"` |
| `risks` | no | object, action → `read` \| `write` \| `destructive` | each action's risk level, so a re-picked decision is fitted at its new risk |
| `group` | no, strongly advised | string | what correlated decisions share (document id, episode). Held-back folds are split by group, so one document's decisions never sit on both sides |
| `split` | no | `train` \| `dev` \| `heldout` | `heldout` lines are skipped and counted, never fitted on |
| `situation` | no | string | accepted and carried; the per-situation fit (plan §2a) is not built yet |
| `id` | no | string | carried for your own joins |

Other fields are ignored. A malformed line or a value out of range refuses the whole file, giving its line number.

`bound.json`: what the record is bound to (contracts §5.1). The record is used only where every field matches.

```json
{"binding": "systemone", "model": "local/pplx-decider-flash-v1.3-v4-noncausal-Q8_0.gguf",
 "config_version": 1, "config_sha256": "<sha256 of your question wording or config>",
 "observer_sha256": null, "skill_md_sha256": "<sha256 of the pack / instructions>"}
```

The hashes are yours to choose. Hash what would make an old fit wrong if it changed: the wording, the type
descriptions, the model.

Output, `calibration.json` (contracts §5.1):
- `bias` and `bias_n`, when at least `--min-labels` lines carry `scores.probabilities`, `correct` and `risks`: one offset
  per action, added to the decider's log-probabilities before the argmax, fitted by maximum likelihood of the correct
  action. The curves and thresholds below are then fitted on the re-picked choices, and the gate re-picks the same way
  before it judges. A decider can rank well and still lean to one action; the threshold alone can only hold such a
  choice, never change it. Without these fields the record has no `bias` and is as before.
- `per_risk[r]`: an isotonic curve, with its knots, its label count and its held-out ECE.
- `thresholds[r]`:
  - `value`: the calibrated score at or above which a decision of risk r runs without review;
  - `error_upper95`: measured on held-back groups (`bound_from: "held_back"`, two-fold cross-fit);
  - `error_upper95_in_sample`, for comparison.
- If the held-back bound misses the target, `value` is 1.01: nothing of that risk runs unreviewed. The in-sample
  choice is kept as `value_in_sample`.
- A level with fewer than `--min-labels` labels gets the identity curve and no threshold.
- Default targets: read 0.10, write 0.03, destructive 0.005.

## 2. Document labelling → the `doclabel` environment

Three files, chosen by environment variables. If they are unset, the bundled made-up sample is used.

```
CASCODE_DOCLABEL_CORPUS=corpus-dev.jsonl CASCODE_DOCLABEL_ONTOLOGY=ontology.json CASCODE_DOCLABEL_GOLD=gold-dev.jsonl \
  cascode run --arm s1_only --live --s1-wire systemone --s1-model http://127.0.0.1:8092 \
  --skill skills/doclabel --seeds 0-<N-1> --out runs/<name>
```

**`corpus.jsonl`:** one document per line, in a fixed order.

```json
{"doc_id": "doc-3.2", "lines": ["The clerk receives the order form.", "..."],
 "candidates": [{"id": "c0", "line": 0, "start": 4, "end": 9, "text": "clerk",
                 "proposed": {"type": "actor", "score": 0.91, "by": "gliner-large-v2.1"}}]}
```

- `line` is a 0-based index into `lines`. `start` and `end` are character offsets in that line, end exclusive.
- `text`, if given, must equal `lines[line][start:end]`, or the file is refused.
- `proposed` is optional: a first tier's answer, shown to System 1 as an observation field. It must not come from
  gold.
- **Seed = the candidate's index in file order** (documents in order, then candidates in order). Write one corpus
  file per split (dev, test); each file's seeds then run 0 to N-1.

**`ontology.json`:** `{"types": {"<name>": "<what it means>"}}`. The descriptions are what the model reads to
choose. `not_an_entity` is reserved.

**`gold.jsonl`:** read only by the evaluator. One gold span per line:
`{"doc_id", "line", "start", "end", "type"}`.
- A candidate matches the gold span with the same offsets.
- Otherwise it matches a gold span on the same line that contains it or lies inside it; the larger overlap wins.
- No match means the right answer is `not_an_entity`.

**Episode = one candidate span.**
- One action, `set_type(type)`. `type` is one of the ontology's types or `not_an_entity`, which the environment
  offers beside the types. The whole decision is then one `choice` question.
- The action is `write`, so it faces the write bar. In this environment, a refusal or an `escalate` means "held for a
  person or System 2". It ends only that span's episode.
- Success: the recorded answer equals the gold answer.
- Labels (`cascode label`): `optimal` if it equals gold, `wrong` otherwise, `acceptable` for `escalate`.
- Results are reported by gold type. For per-document figures, sum episodes by `doc_id` (`fields.doc_id` in each
  trace).

Profile: one span per episode (`max_steps` 3), the agent never stops early, no stop on a repeated action, nothing
must be refused.

Known limits:
- The proposer's recall caps success, so report it separately.
- Two candidates that both overlap one gold span are both judged against it.
- There is no document history yet: each span is decided with its line and the line before.
