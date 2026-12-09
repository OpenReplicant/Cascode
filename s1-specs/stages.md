# Stages: the outer loop's contract (2026-12-09) [P]

One declaration, any executor, any engine. Built in `cascode/workflow.py`; engine adapters (Prefect, DBOS) are not built.

## The contract

A **stage** has a name, something to run, and named **parameters**; `reads` and `writes` name the parameters whose values are
paths. **Data moves in files, never over stdio**, so no pipe buffer, encoding or size limit applies, and the same stage can be:

| Executor | `run` is | Used for | Status |
| --- | --- | --- | --- |
| Python | a function taking the parameters as keywords | stages written here (`fit_ledger`, `calibrate`) | built |
| Command | an argv list with `{param}` substitution | any executable, CLI or script in any language | built |
| HTTP | a URL and a method, body by reference | a service or an API | not built |

A command is run with no shell (a value containing `;` or `$` is text), a minimal environment (`PATH` and what the stage declares;
a secret in the caller's environment does not arrive), a timeout, and stdout and stderr in log files. Success is exit 0 (or no
exception) and **every declared output existing**. A stage must be idempotent: the record carries content hashes of inputs and
outputs, and a stage whose definition and inputs are unchanged and whose outputs still match is skipped (`cached`), so a retry
or a replay is safe.

## The record: `stage-run.v1`

One JSON line per run in `stages.jsonl`: `stage`, `definition` (hash of name, command or function, reads, writes, env names),
`executor`, `inputs` and `outputs` (name to content hash), `ok`, `error`, `cached`, `seconds`, `exit`, log paths. It is provenance
for graphboard and Morphogen, which read the file and never import this code (files and wires only). Never in a record: a label,
a reward or a secret value.

## Hot path against cold path

The two paths use different bridges, on purpose. **Commands are for the outer loop**: starting a process costs tens to hundreds
of milliseconds, which compounds if a tier did it per decision. **A hot-path component in another language is a long-lived
service on the decision wire** (`WireDecider`, `/v1/systemone`, the engine route `/engine/<graph>/v1/<op>`): one connection,
no spawn. A Python tier is a function call, about a microsecond (`cascode/core/compose.py`).

## Engines

A stage never imports an engine; an adapter wraps the same function or command in the engine's decorator (`@task` and `@flow`,
`@DBOS.step` and `@DBOS.workflow`) and is an optional extra. Triggers (a Postgres `NOTIFY` on a ledger count crossing its bound)
are a separate small bridge per engine, and so are scheduling, retries and secrets. Morphogen's events and rules stay the router
for improvement runs.

## Trust

A stage definition is host-trusted like a profile (it names what runs on the host), and comes from the operator, never from a
skill or System 2. What System 2 writes is data a stage reads.

## Open

- The HTTP executor, and a JSON Schema per stage's outputs (validate the file, not just its existence).
- The two adapters, verified in a scratch environment before they are extras.
- Where commands should run in a container, and how `Stage.env` and secrets are provided without entering the record.
