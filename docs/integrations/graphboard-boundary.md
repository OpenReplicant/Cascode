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
3. One blank `start.sh` conversation end to end: the agent (graphboard's today, Substrate's manager later, S-239), Cascode
   and Morphogen have never run together.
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

## The wire, and the engine behind it (decided with the user 2026-12-09; built the same day)

**Retired 2026-12-12.** Cognee is the memory engine (Substrate S-246) and Postgres is not required (S-247); graphboard's
`/engine/` route and Cascode's `WireStore` are gone. A cascade keeps its cases in `MemoryStore`: they hold answers, so they
stay out of memory the agent's hooks recall. Kept below as the record.

**Decision.** Postgres is the engine of choice (the user: "I kept coming back to Postgres"; it holds the data types through
its extensions). The wire is a small contract and the engine is an implementation detail behind it.

**Operations, by what they serve** (graphboard `enginewire.py`, `POST /engine/<graph>/v1/<op>`, built on branch
`engine-wire`; Cascode's client is `cascode/core/store.py`):

| Operation | Serves | Best on |
| --- | --- | --- |
| `node`, `get` | cache entries, situations, skills, with source and provenance | Postgres rows (JSONB) |
| `count` (atomic add on an edge's named number) | the ledger; call rate over episodes | Postgres (`ON CONFLICT ... DO UPDATE`); SQL beats a graph engine here |
| `edge`, `neighbours`, `ancestors` | the situation hierarchy and backing off, provenance, impact | recursive queries over an edge table |
| `vector`, `nearest` | the kNN tier, same-or-new matching | pgvector |

Built: all of the above. **Not yet built, same contract style:** `append`/`scan` (event streams: traces, feedback, labels,
with `LISTEN/NOTIFY` for the monitor), `search` (full-text and fuzzy names), named parameterised `query` (graphboard's
registered queries generalised; no arbitrary SQL crosses the wire), row-level security per caller (the privacy rules).

**The graph in "graphboard".** The store is nodes and edges; the graph is the model and its projections, not a requirement
on the engine. Projections come from the same rows: RDF (ontologies, SPARQL, the crisp checks), networkx, and a Cypher
graph. On Postgres there are two different extensions (read 2026-12-09 at their repositories, not run here):
- **Apache AGE** is a property graph database inside Postgres (its own vertex and edge tables, `agtype`, openCypher): a graph
  to project into, or a source. Official 1.7.0 (2026-01-21); EDB packages 1.8.0 for Postgres 18 only.
- **pgGraph** (`github.com/evokoa/pggraph`, Evokoa, Apache-2.0, 1.2.1 of 2026-09-23, Rust/pgrx, Postgres 14 to 18) is a derived
  graph index over ordinary tables: the tables stay the source of truth, `graph.build()` compiles forward and reverse CSR
  edge stores, and SQL functions in the `graph` schema query them (`traverse`, `neighborhood`, `shortest_path`,
  `weighted_shortest_path`, `connected_components`, `search`, `find_related`, `aggregate`; subsets of Cypher and GQL as
  `graph.cypher()` and `graph.gql()`). Its own docs say it is not a full Cypher, GQL or SPARQL engine and that topology
  changes need a sync (manual or trigger) or rebuild. Native SQL/PGQ was reverted from Postgres 19 (2026-09-07), and pgGraph does not depend on it.
- **pgContext** (same maker, Apache-2.0): hybrid dense plus full-text retrieval with rank fusion, filter-aware ANN. A candidate for
  `nearest` and `search`, to measure against pgvector; the vendor's benchmarks are marketing until we run them.

Where each would help: `ancestors`, impact analysis, path explanation and clustering of same-entity candidates
(`connected_components`) are what pgGraph does over the `gb_edge` rows without copying them. The hot, high-churn parts (the ledger's
counts, the cache's keyed lookups) stay plain SQL and do not belong in a graph index. Not adopted yet: no query needs it,
and the pgGraph image has Postgres, pg_cron and its extension but no pgvector (by its Dockerfile), so the stack would need
an image with both.

**`Files` stays a possible backend**, not an engine to drop (the user): it needs a file format and an *encoder* (what turns
files and external sources into internal structures, as graphboard's own encoders do). Today it is the reference engine
and the default of the route when `GRAPHBOARD_PG` is not set: one writer, kept under the board root, rewritten after each write.

**Tested.** graphboard: 111 tests pass (2 new: the operations and a reopened engine over HTTP; refusals), Postgres
tests skipped, so `get_node` and `ancestors` on Postgres are written but not run against a database. Cascode: `tests/test_store.py` runs the same
checks on `MemoryStore` and `WireStore` (stand-in server), and the real route was driven once by hand
(cache learned in one cache and hit by a fresh one, ledger 40 of 40, ancestors, nearest).

**Open.** Substrate removed Postgres on 2026-12-08 (S-228); it needs one service again as the knowledge store, which is a
Substrate decision (a row there). The cache's lookup is a localhost call per decision step on a miss: measure before adding
anything more than the read-through memo it has.

**Polygres (read 2026-12-09, marketing pages only).** Evokoa's managed platform over Postgres: relational records plus semantic,
graph, full-text and hybrid retrieval, an SDK, CLI and Runtime API, and use-case tiles for agent memory and grounded answers;
"your source remains the system of record". It overlaps graphboard's index over sources that stay where they live and its
recall. What graphboard has and the pages do not mention: per-item provenance and citations, review and approval, sealed
boards, and the link to the cascade and the judge. The duplicated layer is the graph index and hybrid search engine; the
reason to use pgGraph and pgContext (open source) there is to not write it. The wire stays the contract, so that swap is
one backend.
