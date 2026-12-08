# A graph for shipping a compiled skill (proposal, 2026-12-07) [P]

**Origin (the user, 2026-12-07):** the precondition tree, the belief state and its transitions, the kNN memory and the
questions distillation finds are all graphs. A skill could ship its compiled form as one graph that an engine loads.
Related work turns SKILL.md into a graph; this goes further, because the graph holds what was *distilled* (which
source answers each test, calibrated thresholds, learned transitions), not only the document's structure.

## What already exists (read 2026-12-07)

- **graphboard** (`../graphboard/graph.py`, `export`): `graph/nodes.jsonl` (`id`, `type`, `term`, `title`, `fields`,
  `evidence`), `graph/edges.jsonl` (`source`, `relation`, `target`), and `graph/graph.ttl` (Turtle via rdflib); SPARQL
  over it (`graphboard query`), traversal with NetworkX. Its `experience` pack learns what each action changes by
  counting over harness traces: the transition part of plan §2d step 5, already started there.
  **Gap:** edges carry no properties, and transitions, probabilities and counts live on edges.
- **Papers** (from search results, not read in full): SSL (arXiv 2604.24026) normalises SKILL.md into a three-layer
  graph with an LLM; AIP (arXiv 2606.04781) compiles skills into typed execution graphs; SkillDAG (2606.03056) and
  Graph of Skills retrieve over skill-relation graphs; GraphSkillAA (2609.20455) updates a skill graph with
  validation and rollback; HiSkill (2607.25853) builds skill graphs from trajectories. IBM's study found skill graphs
  did not beat a tuned hybrid retriever for *retrieval*. Retrieval is not our use: ours is execution and gating.

## Property graph or RDF: separate layers, shipped separately

| Layer | Form | For | Required? |
|---|---|---|---|
| **Core** | property graph as JSON lines: `nodes.jsonl`, `edges.jsonl`, edges with `fields` | the engine: gating, the belief state, transitions, the chooser | yes, if the skill ships a graph |
| **Vectors** | `embeddings/<model>.jsonl` (`id`, `vector`) or a binary sidecar, the model named and pinned | kNN, similarity edges, retrieval | optional |
| **Semantics** | RDF projection (Turtle or a JSON-LD context over the same ids); ontology terms mapped to shared vocabularies | interop, SPARQL queries, crisp inference (types, subclass, consistency) | optional, derived from the core |

Why not one of them alone:
- **The reasoning we need is probabilistic** (calibrated answers, Dirichlet counts, expected information gain).
  RDF/OWL reasoning is crisp and monotonic; it cannot weigh a 0.93 against a 0.99 threshold. That reasoning is the
  engine's code over the property graph.
- **Edge properties are native to property graphs** (probabilities, counts, thresholds on `requires` and
  `transition` edges). RDF needs reification or RDF 1.2 triple terms for them, which is workable but heavier.
- **RDF earns its place at the boundary:** naming things so other skills and maps agree (graphboard already maps its
  terms to known prefixes), SPARQL for people and agents asking questions about a skill, and crisp checks (every
  destructive action has a confirmation test; no test answered by an unpinned source).

**Operations, not files (the user, 2026-12-07, from graphboard's design):** the interface is a set of operations
(`upsert_node`, `upsert_edge`, `neighbours`, `query`, `nearest`, `count`, `export`, `import`), each implemented per
backend, so the whole stays modular and an engine that does several jobs at once (graph, vectors, query) beats
sidecars. The JSON-lines files below are the *interchange* form a skill ships and any backend imports, not storage;
"sidecar" embeddings are an export detail. graphboard is the natural owner of the operations layer
(`../graphboard/docs/harness-requests-2026-12-07.md`).

So: the core is a property graph in JSON lines (graphboard's row shape, plus edge `fields`); RDF is a projection a
tool derives when needed; embeddings are a sidecar. Engines are adapters: LadybugDB (an embedded Kùzu fork, Cypher, a
vector index) for property graphs, rdflib or an RDF store for the projection. None is part of the standard.

## Node and edge types (first cut, from what the harness has)

Nodes: `action` (risk), `test` (a typed question: noul, choice, score), `fact` (a belief-state variable),
`source` (rule, lookup, decision model, kNN, System 2: each pinned), `state` (a kNN exemplar), `question` (from
distillation, with its kind as one provisional coding).

Edges, with `fields`:
- `requires` action → test (`threshold`, `risk`)
- `answeredBy` test → source (`calibration_id`, error bound): the cascade, per test
- `dependsOn` fact → fact (the belief state's structure)
- `transition` fact → fact, labelled by action (`counts`: a Dirichlet posterior; plan §2d step 5)
- `settles` action → fact (what a lookup makes certain: the chooser's gain)
- `similar` state → state (`cosine`, the embedding model)

## Rules that carry over

- The graph is part of the skill: pinned like the rest; a changed graph is a skill edit (calibration refit).
- Graders, labels and gold never go in it (CLAUDE.md; feedback.md §2).
- Generate and judge stay separate: System 2 or a coding agent proposes graph edits; Morphogen judges.

## Test

1. Export what the τ² skill has today into this form (actions, the confirmation `requires`, the belief facts, the
   chooser's `settles` edges) and load it back: the runtime from the graph behaves the same on the offline τ² tests.
2. Add `transition` edges from train traces (plan §2d step 5) and the RDF projection; one crisp check in SPARQL (every
   destructive action has a confirmation test).
3. Agree the row shape with graphboard (edge `fields` is the one addition) before proposing it to the standard.
