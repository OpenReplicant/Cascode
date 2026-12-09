# Cascode and graphboard: who owns what (2026-12-09) [P]

Written so that neither project builds the other's half. It rests on a read of graphboard's `HANDOFF.md`, its `docs/`
headings and the heads of `calibrate.py`, `bench/pet_cache.py` and `bench/learn.py`, and on this repo's code. The owner
decides; nothing here changes graphboard. The rule stands: files and the `/v1/systemone` wire only, no imports.

## The boundary

| | Cascode (this repo) | graphboard |
| --- | --- | --- |
| Decisions | the cascade: cache, rules, kNN, decision model, System 2; trace with the tier that answered | answers certain questions from the board (`queries.yaml`, `POST /c/<board>/v1/systemone`), one source in the cascade |
| Calibration | the fit, the held-back bound (`calibration/record.py` cross-fits by group), per risk and situation | records the decisions and the people's labels; writes labelled-decision lines |
| Rules and cache | owns the tier interface and what is learned from traces | stores what is learned (`transition` links with counts) and serves it as queries |
| Vectors, nearest, counts | calls them | `engine.py` (Postgres + pgvector) implements `embed`, `nearest`, `count` |
| Extraction (text to graph) | none | owns it (PET, Re-DocRED) |
| Recall, memory | none | owns it (LongMemEval, LoCoMo, MemoryAgentBench) |
| Judging | none: nothing here grades its own output | Morphogen judges cells; graphboard's `policy/` is one |

## Duplicated today, and the fix

1. **`calibrate.py` (graphboard) copies `cascode/calibration/fit.py`**, and said so. Its record is `decision/1`
   (yes/no, a verdict of yes, no or ask, and a user label with its basis); ours is `schemas/labelled-decision.schema.json`.
   Fix: graphboard maps its record to labelled-decision lines and calls `cascode calibrate --decisions FILE
   --bound-to BOUND.json`, then drops its fit. Two things move the other way. (a) graphboard added a refinement the harness
   lacks: the accepted region never reaches where the curve says the other answer is as likely. The harness takes it
   (a Changes entry in harness-spec, with a test). (b) `decision/1` has the user's label and its basis, which is the
   typed feedback of plan §6c-to-be (a rephrase is not a thumbs-down); `label_source` gains a feedback type there.
2. **`bench/pet_cache.py` is a cache tier**, keyed by (situation, head lemma), measured as a ceiling. The harness
   never built its two cheap tiers (plan §7 step 2). Fix: build them here as `Decider`s, with the trace saying
   which tier answered. graphboard's measurements are the first spec: key by situation and head lemma, fed only by
   answers System 2 or a person gave, disabled when dev gold conflicts for a key.
3. **`bench/learn.py` is an order desk with hidden rules**, scored over episodes, with arms none, notes and recall.
   This repo's order desk is the same idea with a sealed evaluator. Fix: keep graphboard's three arms as the memory
   arms of the headline curve and run them on one environment. Which one is for the two owners to choose.
4. **graphboard's experience pack and the harness's rules tier are one object** (`harness-requests`, item 2). The pack
   learns `transition` links with counts. The harness reads them as registered queries (`bindings/graph_first.py`
   already does) and does not learn a second copy.

## Not duplicated, only joined

- PET: graphboard's `bench/pet_export.py` writes the three neutral files that `cascode/envs/doclabel.py` reads. That is
  the intended wire, not overlap.
- The recall benchmarks stay with graphboard. The harness has no recall.

## What graphboard needs from here, in order

1. The two tiers (item 2 above): an exact cache and a kNN, so graphboard's `pet_cache.py` and `engine.py` prototypes
   have a home and a measure. This also gives the paper its first headline curve.
2. The calibration refinement (item 1a), so graphboard's `calibrate.py` can go.
3. One blank `start.sh` conversation end to end: graphboard's agent, Cascode and Morphogen have never run together.
4. A labelled-decision `label_source` for feedback types.

## The compile direction: graphboard's data becomes Cascode's fast tiers (the user, 2026-12-09) [P]

A voice assistant, built in Substrate as its first agent configuration (the user, 2026-12-09), should have a graphboard board: what it knows (contacts, devices, rooms,
preferences) and what happened (each decision, the tier that answered, the person's reaction, learned transitions).
The fast tiers are then built from that board, not from a second store:

1. graphboard exports decisions as labelled-decision lines (`label_source` says where each label came from; feedback gets
   its own types, so a rephrase is not a thumbs-down) and the board's experience as `transition` links with counts.
2. Cascode fits the cache, kNN and rules tiers from those and calibrates them per risk and situation.
3. The compiled tiers return to the board as part of the skill graph (`s1-specs/skill-graph.md`), served as
   registered queries on the `/v1/systemone` wire. Cascode keeps no store of its own.
4. Morphogen judges a new tier on held-out decisions before it replaces the old one.

Two rules: no label, reaction or reward reaches a decision state (graphboard's `sealed: true` check is run on the
export that feeds a fit), and a tier records which feedback types it was fitted on.

**Configured, not coded (the user, 2026-12-09).** The cascade is an ordered list of tiers named in configuration (the profile,
`s1-specs/modules.md` §2), each tier a `Decider` that may be absent; a cascade of only the decision model and System 2 stays
valid. The compile steps above are a workflow of stages with file contracts between them (export, fit, calibrate,
judge, promote), each swappable or skippable and runnable by a person, Morphogen or an agent. No stage may assume
another is present. The voice assistant is not an environment of this repo: it is a Substrate configuration that the
harness and the paper cite as an example in action; its benchmarks (tau-Voice, SLURP/MASSIVE) belong to that configuration.

## Where each new piece lands in graphboard (2026-12-09, after core/situation.py and core/tiers.py) [P]

The loop now has three things that accumulate and get queried. Each is graphboard's to store; none should grow a second
store here.

| Cascode piece | What it holds today | In graphboard | Wire today |
| --- | --- | --- | --- |
| `Ledger` (right/wrong per situation and tier) | a dict, loaded from JSON | `transition`-style links with counts (`count` operation, `engine.py`), one per (situation, tier) | read: a registered query on `/v1/systemone`; write: the evaluator's export, by files |
| `ExactCache` entries | a dict in memory, lost at exit | nodes keyed by the state hash, with the answers as fields and the source (`s2`, `person`) as provenance | read: a registered query (what `bindings/graph_first.py` already does); write: MCP / files |
| a kNN tier (not built) | none | `nearest` over embeddings (`engine.py`, Postgres + pgvector), the model named and pinned | none yet: graphboard's engine has no wire (its HANDOFF) |
| `Situations` (rules over state fields) | a spec in config | the situation ontology with a typed hierarchy, so a sparse situation backs off to its parent ("door of unknown colour" to "door", plan §2a) | files; graphboard's typed hierarchy is the part Cascode does not have |

What this saves: the cache and ledger survive across sessions and agents without a store in this repo, every entry has
provenance, and a person can read and correct them on the board (a correction is a `person` source, which the cache
already trusts). What it needs from graphboard: a wire for write and `nearest` (its engine has none yet). Until then the
dict-backed versions here are the reference implementations, and the swap is one class per piece, not a redesign.
Nothing here asks graphboard to import Cascode code, or the reverse (files and wires only).
