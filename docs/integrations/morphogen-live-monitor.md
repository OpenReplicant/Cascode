# A live monitor for Morphogen, decoupled by files (proposal, 2026-12-08) [P]

The user (2026-12-08): Morphogen was planned as a full MAPE-K system around a cell (Improver, Adversary, a
segregated Judge); there should be a live monitor. Morphogen's base has no other dependencies. It may work with
graphboard and this harness only through interfaces, the way it already uses Backstage catalog files as a
file-based schema that graphboard ingests when it wants.

Status checked in `../Morphogen` (main plus `dogfood-switch`, 2026-12-08): the Judge is built (judge, measure,
intake, the evidence log, per-case verdicts, verdict budgets). Observers measure only during a judged run. The
optimizers and the worker and reviewer agents exist, but the improve loop (PLAN 8g) and the Adversary (8h to 8j)
are not built. Live, reactive monitoring is not in Morphogen's plan yet.

## The rule: three files, no imports

Morphogen's contract (`../Morphogen/docs/contract.md`) already has two files between it and a mapper. This adds a
third. No side imports another's code or calls another's API; each reads files it can validate against a schema.

| File | Written by | Read by | Schema |
|---|---|---|---|
| Catalog entities (cells under `spec.morphogen`) | a mapper or a person | Morphogen; graphboard ingests | Backstage + Morphogen's cell fields (existing) |
| Evidence records (JSON Lines) | Morphogen's Judge | a mapper, graphboard | `evidence-record.v1.json` (existing) |
| **Events (JSON Lines), new** | any managed component (here: the harness's monitor) | Morphogen's Improver; graphboard ingests | `event.v1.json` (proposed below) |

So Morphogen still runs alone: with no events file, the Improver works on request, as today. The harness runs
alone: it writes events whether or not anyone reads them. graphboard is optional to both: it ingests the three
files for knowledge (diagnoses, repair memory) and offers what it learns back only as files (catalog entities, or
a rules file the Improver may read).

## The event record (proposed `event.v1`)

One JSON object per line, append only. It extends today's `<run>/monitor.jsonl` line with what substrate-note.md
already proposed (versions, run directory, timestamp) and a reference to the cell it concerns:

```json
{"schema": "event.v1", "at": "2026-12-08T14:02:11Z", "source": "component:s1pair",
 "entity": "component:tau2-retail-skill", "cell": "tau2-retail-skill",
 "versions": {"harness": "09118fc", "skill": "5cf44756"}, "run": "runs/t2-pair-flash-precond-train74",
 "kind": "s2_invalid", "signature": "s2_invalid:unknown params requires__*",
 "detail": "unknown params ['requires__confirmed', 'requires__order_ok'] for exchange_delivered_order_items",
 "severity": "warn", "stop": false, "first_seen": true}
```

- `entity` and `cell` are Backstage references, so graphboard can join an event to the map with no extra keys.
- `signature` is the normalised form used to group and to look up known diagnoses; `first_seen` marks a new one.
- Never in an event: reward, `goal_met`, labels, gold or any held-out value (this harness's rule; also the
  Judge's).

## Two speeds (what others do, and where it lands here)

Sources and the survey: harness architecture §11 and this conversation's research (VIGIL 2512.07094, real-time
detection and repair 2608.02464, self-healing pipelines 2608.01955, HarnessFix 2606.06324, AgentTether
2607.06273). They converge on cheap deterministic monitors first, a model only for new failures, a separate
supervisor, rollback and rerun, and a repair memory. Their stated gap: repairs that are trusted because they ran,
not judged on cases the repairer never saw. That is the Judge's job here.

1. **Inside a run, in the component, seconds.** The harness's own monitor rules: stop the run, rerun an episode,
   or go on. No Morphogen needed. Writes an event either way.
2. **Across runs, in Morphogen, minutes to hours.** The Improver tails events. A known signature maps to a known
   cell and approach (rules: System 1). A new one goes to a model diagnoser (System 2). It opens an improve request
   on the cell (PLAN 8g), a worker writes the candidate, the Judge rules on a small fixed seed set, a person
   merges. A diagnosis that recurs and is confirmed by verdicts becomes a rule: the manager compiles itself the way
   a skill does.

## The cells this harness would declare

Two, after §11's two kinds of edit, both in `catalog-info.yaml`:
- `s1pair-harness`: `change` = the harness code (controller, parsing, adapters, monitor); judged by rerunning the
  same seeds, old against new; no recalibration.
- `tau2-retail-skill`: `change` = `skills/tau2-retail/**`; judged on held-out tasks after recalibration.

Both need a seed set small enough to judge in reasonable time (τ² verdicts run through NIM and a single-slot GPU)
and large enough for the sign test (Morphogen 8r: at least 7 groups at alpha 0.01).

## Asks

- **Morphogen:** `event.v1` beside `evidence-record.v1` in its schemas and contract; the Improver (8g) reads an
  events file as one optional trigger. Proposed, not edited there: Morphogen's owner decides.
- **graphboard:** ingest events and evidence; keep signature → diagnosis → fix → verdict; export known rules as a
  file.
- **This harness:** write `event.v1` lines (today's `monitor.jsonl` plus the new fields); flag new signatures, not
  only systematic failures; declare the two cells.

Replay test once built: the two bugs of 2026-12-08 (tau2-retail Changes 17). Would the Improver have opened the
right request on the right cell, and would the Judge have passed the fix?
