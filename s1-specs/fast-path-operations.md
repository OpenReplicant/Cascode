# Fast-path operations: the queries and algorithms a decision can afford (2026-12-09) [P]

What a cascade tier may run *instead of* a model call. This is the fast path, not System 2's context enrichment: it is
bounded in time and answers or passes. Each family says which question it answers, what expresses it well (SQL, a rule
matcher, kNN or clustering, an LPG, RDF, a trigger), what it needs from the store, and where it stands. Nothing here is
decided unless a row says so; read it with `docs/integrations/graphboard-boundary.md` (who owns what) and plan §2a-2c
(situations, tiers, compiling).

**Latency classes.** *Hot*: in the decision step, in process or one local call, milliseconds (the voice assistant's budget is
tens). *Warm*: between steps, tens to hundreds of milliseconds, may cost one query. *Cold*: offline or on a schedule (fitting,
clustering, the compile workflow). A tier that cannot answer hot passes, and a miss costs nothing but its time.

## The families

| # | Family | Question it answers | Expressed as | Class | Store needs | Status |
| --- | --- | --- | --- | --- | --- | --- |
| 1 | Exact match | have we answered exactly this before? | key lookup | hot | `get` by key (hash index) | built: `ExactCache` on a `Store` |
| 2 | Predicate match | which situation is this; does a rule apply? | conjunction of conditions over state fields | hot | none (in process); rule tables if rules grow to thousands | built: `Situations`, rule tier |
| 3 | Pattern match | do these facts hold *together*, linked by these relations? (a precondition, an unfinished plan, "authenticated and the order is theirs and not shipped") | a conjunctive graph pattern: Cypher or GQL subset (LPG), SPARQL or Datalog (RDF), or a registered query | hot to warm | graph read; rebuilt index if large | partly: graphboard's registered queries on `/v1/systemone` (`bindings/graph_first.py`) |
| 4 | Counting with bounds | how often right in this situation, and how sure are we? | atomic add, Wilson bound, Beta posterior | hot (read), warm (write) | `count`, aggregates | built: `Ledger`, `fit_ledger`, `cascode ledger` |
| 5 | Nearest case | what did we do in the most similar past case, and how close is it? | kNN over embeddings; filtered ANN; hybrid dense plus full-text | hot to warm | `vector`, `nearest` (pgvector; pgContext to measure) | operation built; no tier yet |
| 6 | Text and fuzzy match | which name or phrase is this, despite typos and mishearing? (contacts, devices, ASR error correction) | full-text, trigram, phonetic codes | hot | text indexes | not built |
| 7 | Clustering and same-or-new | is this a new thing or a known one; which group? | nearest centroid (hot); connected components over similarity edges, k-means, HDBSCAN (cold) | hot or cold | `nearest`, components | graphboard's same-or-new exists (`same.py`); no shared op |
| 8 | Hierarchy and backing off | the situation is sparse: what is its parent's record? | ancestors, descendants, least common ancestor | hot | `ancestors` | built (the wire and both stores) |
| 9 | Paths and impact | what leads to the goal; what depends on this? | shortest and weighted path, reachability, bounded traversal | warm | graph traversal | not built |
| 10 | Transition models | what usually happens after this action in this situation? | counts on edges (Dirichlet), expected next state | hot (read) | `count` on transitions | graphboard's experience pack writes them; the harness reads them as queries |
| 11 | Choosing among tiers or arms | which tier should answer here, exploring a little? | Thompson sampling or UCB over the ledger's counts | hot | the ledger | not built (the router is rule-gated, not exploring) |
| 12 | Windows and sequence | what just happened; is this a repeat; is a rate exceeded? | window functions, recent-N, time buckets | hot | event stream, scan by time | partly: the controller's repeat rule; streams not built |
| 13 | Novelty | have we seen anything like this? | distance to the nearest case above a bound; rare-context counts | hot | `nearest` | built in process (`novelty.py`); not on the store |
| 14 | Constraints and policy | is this allowed (privacy, sealed, risk)? | SQL constraints, RLS, SHACL-style crisp checks | hot | per-caller rules | graphboard's checks and `sealed`; RLS not used yet |
| 15 | Calibrated lookup | what is this score worth in this situation? | isotonic curve or table lookup | hot | the fitted record | built: `calibration/` |
| 16 | Reactive triggers | tell me the moment these conditions become true | a row trigger with a `WHEN` condition plus `NOTIFY`; incremental views; a Rete-style matcher | event | trigger and subscribe | not built |

**Not on the fast path:** an LLM call, global graph analytics, clustering a whole corpus, anything unbounded. Those are cold or
System 2's.

## Which model for which family

- **SQL and plain data** carry families 1, 4, 6, 12, 14, 15: keys, counts, text, windows, constraints. This is most of the
  hot path, and a graph engine adds nothing to it.
- **A rule matcher** (an in-process evaluator now; Datalog or a Rete network later) carries 2, 3, 16. Working memory as triples is
  Soar's own form, which is why RDF or Datalog fits conjunctive patterns well. Edge properties (counts, probabilities) fit an
  LPG better; graphboard reifies them in Turtle today, which shows the friction. Choose per query, not once.
- **kNN and clustering** carry 5, 7, 13: pgvector now; pgContext is the candidate for filtered ANN and hybrid retrieval, to
  measure on our own queries before it is a default.
- **A graph index** (pgGraph, or recursive SQL at this scale) carries 8 and 9. Hierarchy is built on plain SQL already.
- **Triggers** are family 16 and the way to run 3 incrementally: the first use is the compile trigger of plan §2a, a threshold
  on ledger counts that notifies the compile workflow (nothing polls).

## Decisions

**1. The store backend (proposed; the user may veto).** The base is **upstream PostgreSQL 17 plus pgvector, in one Containerfile Substrate
owns.** Extensions are added behind the wire, per capability, once measured on our queries: pgGraph (families 8, 9; PG 14-18,
Apache-2.0, 1.2.1), pgContext (families 5, 6; PG 17 and 18, Apache-2.0, 0.3.0), Apache AGE if a Cypher graph is wanted (1.7.0.1 on
17 and 18), `pg_trgm` and `fuzzystrmatch` for family 6. Not Evokoa's platform as the store: Polygres is a commercial
managed service, and the two extensions are young (pgContext's first release was 2026-07-21; its benchmarks are the vendor's,
on an Apple M4). Their open extensions are worth using exactly because the wire keeps each one replaceable. `Files` stays a
backend for small and offline use (it needs an encoder), and SQLite a later one for embedded use.

**2. How the loop is configured (partly settled 2026-12-09).** The composition of a cascade is plain Python in a profile file, run in process (`cascode/core/compose.py`: `first`, `guard`, `describe`, `config_hash`, `load_profile`; about a microsecond per decision, so no command-call or interpreter step per tier), described as data for the trace, hashes and the catalog. A profile is trusted host code, never a skill's or System 2's. The rest is not settled. There are two loops. The inner loop (one decision, hot, in process) is
configured by a profile: the cascade's tiers, the router's situations, the gate and the budgets, declared by the environment
(modules.md §2); built so far are the cascade, the router and the store, not the profile file. The outer loop (compile, fit,
judge, promote, over minutes or days) is a workflow of stages with file contracts between them, and any engine can run it:
Morphogen's improve loop already routes events to cells by rules (`docs/integrations/morphogen-events-rules.yaml`), which is the first
candidate, ahead of a general workflow engine. A general engine (RuleGo, Temporal, Prefect, n8n) would be for stages that
need durable scheduling, retries or fan-out, and none is chosen. Next in order: the profile file (inner), the compile trigger (the bridge), then
one outer workflow run for real.

## Open

- Measure, on our own queries and the voice and τ² workloads: pgvector against pgContext (recall and latency on a few
  hundred thousand vectors), and recursive SQL against pgGraph for `ancestors` and impact.
- Whether incrementally maintained views can match graph patterns continuously (not checked here).
- An image with pgvector, pgGraph and pgContext together has not been built.
