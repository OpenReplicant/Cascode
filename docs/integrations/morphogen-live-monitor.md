# A live monitor for Morphogen, decoupled by files (proposal, 2026-12-08) [P]

> **Superseded in part (Substrate S-242, 2026-12-12).** Morphogen is the judge plus practice scoring; it has no
> Improver that tails events and opens requests by itself. Kept: `event.v1` as the record, now one format every level
> writes and reads; the harness's own monitor rules (layer 1 below); signature, diagnosis, fix and verdict kept as
> knowledge (graphboard). Moved: layer 2's reading, diagnosing and proposing belong to an agent (the manager, or the
> agent at that level), and its candidates still reach the judge like any other.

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
{"schema": "event.v1", "at": "2026-12-08T14:02:11Z", "source": "component:cascode",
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
- `cascode-harness`: `change` = the harness code (controller, parsing, adapters, monitor); judged by rerunning the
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

## Changes on 2026-12-08 (built; replayed against Morphogen main after PR #136)

1. **The harness writes `event.v1`.** `RunMonitor` (cascode/experiment/monitor.py) appends one line per alert to
   `<run>/events.jsonl` beside `monitor.jsonl`: `entity`/`cell` = `component:<skill>-skill`, `versions` (harness
   commit, SKILL.md hash), `run`; `signature` normalises numbers, quoted names (`requires__confirmed` ->
   `requires__*`) and lists; `first_seen` is kept per run directory. New alert `harness_error`: the runner's own
   trace fails its c0 contract, which is how bug (a) crashed the run; it is now an event (severity error, stop)
   before the crash. pydantic's `input_value=` is stripped from the detail. No reward, label or score is written.
2. **Two cells declared** in `catalog-info.yaml`, structure only (no `run`): `tau2-retail-skill`
   (`skills/tau2-retail/**`) and `cascode-harness` (`cascode/**`). Rules router:
   `docs/integrations/morphogen-events-rules.yaml`.
3. **Replay** (`morphogen improve --events RUN/events.jsonl --rules ... --dry-run`, on a commit with the cells):
   both bugs group to one signature each and route to `cascode-harness`, which is right (both fixes were harness
   code and System 2's prompt). The loop then refuses: the cell approves no optimizer and has no `run`. **That is
   the finding:** both real fixes were code or prompt edits, which no optimizer in Morphogen's catalog makes. The
   loop needs a worker approach (an agent writing the candidate, Morphogen 8g "Open"), and the harness cell needs
   a `run` (fixed seeds, old against new) and a seed set of at least 7 groups before a verdict is possible.
4. Found in Morphogen: a missing `--rules` file ends in a traceback, not a `morphogen:` error (OSError is not
   caught by the CLI). Not fixed there yet.

## Changes on 2026-12-08 (the `cascode-harness` cell judged; the loop closed once)

1. **The cell has a `run`, offline:** `scripts/morphogen/harness_run.py` runs the BabyAI pair with recorded
   policies (no model calls, about 2.6 s a seed) on `MORPHOGEN_INPUTS/seeds.json`, one run per seed, and prints
   each seed's status or `harness_error`. `scripts/morphogen/harness_score.py` (standard library, from the base)
   scores `completed` per seed against `cases.json`. It measures the harness's health, not task success: the bug
   (a) class. Prompt bugs like (b) need the τ² cell (live, next). The cell approves `worker` only.
2. **Trial** (throwaway clone, Morphogen main at 1f54516): a planted bug (`Run.to_dict` adds `long_run` past 20
   actions, which the c0 contract forbids) broke 8 of 20 seeds; each wrote one `harness_error` event with one
   signature. `morphogen improve --events ... --rules docs/integrations/morphogen-events-rules.yaml` routed it to
   `cascode-harness`, the worker (Claude Code, sonnet) removed exactly the two planted lines on attempt 1, the probe
   on seeds 10-19 gained 0.5. **The judge failed it on 10 held-out seeds** (3 wins, 7 ties, sign test p 0.125 >
   0.01) and **passed it on 40** (seeds 0-39: 17 wins, 0 losses, p 8e-6). So this cell's sets: search 10+,
   private 40 (seeds 0-39 private, 40-59 search, inputs 0-59 in the operator's `morphogen.local.yaml`).
3. Found in Morphogen and fixed there (PR #138): a rule that routes to a cell the catalog lacks (here
   `repeated_call` to the event's `babyai-skill`) stopped the whole batch.
4. (Superseded the same day: `repeated_call` rules now name τ² lookups and route to `tau2-retail-skill`; others stay unrouted, so `--min-severity error` is no longer needed.) The `repeated_call` rule here routed to the event's cell, and no skill other than doclabel was a cell;
   until they are, run with `--min-severity error`.

## Changes on 2026-12-08 (the τ² cell, built, not yet run live)

1. **`tau2-retail-skill` is a judged cell, live.** `change`: `skills/tau2-retail/**` and `cascode/s2/**` (System 2's
   prompt lives in `cascode/s2/client.py`, where bug (b) was fixed; Morphogen accepts the overlap with
   `cascode-harness`). Workload `scripts/morphogen/tau2_run.py`: the pair, live (decider at `CASCODE_DECIDER_URL`,
   System 2 `CASCODE_S2_MODEL`), one run per seed in `MORPHOGEN_INPUTS/seeds.json`.
2. **The reward is recomputed outside the candidate.** `Tau2Retail` writes τ²'s own `SimulationRun` with its
   `reward_info` removed to `$CASCODE_TAU2_SIMS/<seed>.json` when τ² ends; the workload prints it. The scorer
   (`scripts/morphogen/tau2_score.py`, base side, tau2-bench and no harness import, run by
   `${CASCODE_TAU2_PYTHON:-python3}` from the operator's environment, which Morphogen passes under `sandbox: none`)
   looks the task up itself and calls τ²'s `evaluate_simulation` with strict replay. Offline test: gold actions
   then `done` replay to 1.0; the same record with the exchange call and its result removed replays to 0.0; a
   record claimed for another task earns 0.
3. **Limits.** An episode the harness ends before τ² does has no record and counts 0 (as the sealed evaluator
   counts it). Communicate-info checks use τ²'s default semantic judge, a model call in the scorer. A candidate
   runs τ² in its own process and could read gold actions there and emit them; strict replay limits it to what
   those calls earn on a fresh database, but this cell trusts the candidate not to do that, as `cascode/**` code.
4. **Not run yet:** a verdict is two live arms over the held-out tasks (item 17's run of 74 tasks took hours). Set
   sizes from the offline trial: a fix touching a fraction f of tasks needs roughly 7/f held-out tasks, so the
   74 train tasks as private and the test tasks as search, or the reverse.
