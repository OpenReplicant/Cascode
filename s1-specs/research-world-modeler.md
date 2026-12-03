# Research direction: a world modeler agent [R]

Status: idea, not part of the core. Nothing in M0-M10 depends on it. Recorded 2026-12-02 from a
conversation with the user; tags as in the other specs, plus [R] for research.

## The idea

An agent built on this platform that accumulates a **recursive graph world model**: everything it
learns is organised by ontologies, so that it can compute and reason over the graph as another
fast-track (System 1) architecture, and use the graph as memory.

Related idea from the user: **catalogs**. A node can record *how to get* a fact (its source, how
fresh it is, how to verify it), not only the fact. A system then knows when a fact can be looked up
and checks the source instead of assuming. Knowing how to get the right answer is worth more than
storing an answer that goes stale. (The 2026-12-02 session made this mistake twice: it concluded
llama.cpp could not run Deciders, and that Decider v1.3 weights were not public, from second-hand
signals instead of the sources.)

## Where it plugs into the platform

| Platform slot | Role of the graph |
|---|---|
| System 1 provider, `decide(state, questions) -> probabilities` | A graph reasoner answers by inference over the ontology: confident when the graph entails an answer, a flat distribution (abstain) when it does not. Natural cascade, cheapest first: graph -> decision model -> LLM. |
| Handlers / observers | Query the graph to build the state ("this customer had 3 address problems before"). Memory becomes structured facts, not a hint string. |
| Actions | Assert, retract and link are actions with risk levels: adding a fact is a write; changing an ontology is destructive (gated, ledgered, possibly approved). |
| Catalogs | Provenance and freshness per node give the graph a principled confidence: stale or unverified facts score low and trigger a lookup action instead of an answer. |
| Workspace (streams, actions, handlers) | The graph is one workspace among others; chat can be stacked on it. |

## Hard problems

1. **Calibration.** Symbolic answers look certain and are confidently wrong when the graph is stale.
   Confidence must come from provenance and freshness and be measured like any System 1 (M3).
2. **Evaluating the world model itself.** Proposed test: the graph predicts the next observation,
   and a sealed evaluator scores the predictions. This keeps the graph honest and gives the outer
   loop a signal.
3. **Ontology drift.** Changing an ontology invalidates what was learned on top of it (calibrations,
   kNN rungs, handlers). Same fix as for observer changes: bind learned parts to an ontology version;
   retrain or demote on change.
4. **Growth.** Recursive accumulation needs consolidation (merge duplicates, abstract, forget), or
   retrieval cost and contradictions grow without bound.
5. **Who may change the ontology.** The same boundary as the environment: the agent may propose
   ontology changes; whatever grades it (the evaluator, the held-out cases) stays outside its reach.

## Prerequisites in the core

- M3 calibration (per provider), before the graph can sit in a cascade.
- The workspace design (streams, handlers, actions; chat as a stack), so the graph has a home.
- The dual-loop outer loop and ledger, for versioned ontology changes.
