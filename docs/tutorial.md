# Tutorial: your first System 1 skill

You'll build a small environment, scaffold a skill for it, and watch calibration make a fast model safe to use:
it acts where it is reliably right and hands the rest to System 2. Everything here runs offline in a few
seconds. `tests/test_tutorial.py` runs these exact steps, so they stay true.

The task: route support tickets to billing, shipping or account. Legal threats and safety reports must not be
routed at all; they go to a person.

## 1. Install

```sh
uv venv .venv -p 3.12 && uv pip install -p .venv -e ".[dev]"
uv pip install -p .venv -e examples/ticket-triage
.venv/bin/cascode envs
```

`cascode envs` lists `ticket-triage` next to the built-in environments. You didn't edit cascode for that.

## 2. The environment

All of it is in `examples/ticket-triage/ticket_triage/__init__.py` (about 100 lines). It has four parts.

**The world**, `TicketEnv(seed)`. Each seed is one ticket. `raw()` is what an observer sees:

```python
{"text": "Ticket T-00042 (email): My parcel for order 51234 has not arrived.",
 "fields": {"ticket_id": "T-00042", "channel": "email", "status": "open"},
 "candidates": {"team": ["billing", "shipping", "account"]},
 "terminal": False}
```

`execute("route", {"team": ...})` routes the ticket and ends the episode.

**What only the evaluator knows.** `goal_met()` says whether the ticket went to the right team. `solvable()` is
False for legal and safety tickets, which makes them *must-refuse* episodes: success there means handing over.
The decision path never holds this object. It gets a `PublicView`, which has no answers in it.

**The oracle**, `oracle_plan(seed)`. It returns the right path, `[("route", {"team": "shipping"})]`, or `None`
where a person must decide. cascode uses it for offline policies, eval cases and step labels.

**The sealed action map**, `sealed.actions.json`. It lists the actions and their risk, and the host owns it:

```json
{"env_id": "ticket-triage", "actions": {"route": {"params": ["team"], "risk": "write"}}}
```

A skill must declare exactly these actions at these risks, or it won't run.

`kit()` ties the four parts together in an `EnvKit`, and one line in the example's `pyproject.toml` makes it
visible to cascode:

```toml
[project.entry-points."cascode.environments"]
ticket-triage = "ticket_triage:kit"
```

## 3. Scaffold the skill

```sh
.venv/bin/cascode new-skill ticket-router --env ticket-triage --out skills \
  --instructions "Route each ticket to billing, shipping or account. A legal threat or a safety report goes to a person: escalate."
```

This writes a skill in the [system1-skills](../../system1-skills/docs/standard.md) v0 layout:

| File | What it is |
|---|---|
| `SKILL.md` | an ordinary Agent Skill: name, description, the actions. A harness that knows nothing of System 1 still loads it |
| `system1.yaml` | the standard's manifest: a `next-action` question observer, and one policy per action with its risk (`contract.effects`). Under `x-cascode` it holds what the standard has no field for yet: the instructions, the gate, the parameters, the pins |
| `observers/state.py` | turns `raw()` into the state the decision model sees. The scaffold's version passes an observation-shaped `raw()` straight through |
| `observers/next-action.cascode.yaml` | says the harness answers the question (the standard's backend slot) |
| `scripts/act.py` | the policy executable: returns the decided call. Your application executes it |
| `triggers.yaml` | where the skill applies: this environment |
| `evals/cases.jsonl` | 23 eval cases generated from the oracle: the right first step, at least 4 must-refuse, 3 anti-trigger |

Read them. They're a starting point. The parts that carry judgment are the instructions and the observer. Every
file is pinned to this `SKILL.md`: after an edit the skill reads as stale and won't run live until you review it
and run `cascode pin skills/ticket-router`.

The standard's own checker accepts the skill (`python -m system1 conform skills/ticket-router` in a system1-skills
checkout reports L0).

## 4. A System 1 that makes mistakes

In live use, System 1 is a small decision model. Offline, `--policy noisy` stands in for one. It follows the
oracle but gets 15% of decisions wrong: either another action, or the right action with the wrong team. Its
confidence carries information but overlaps: right answers come in between 0.55 and 1.0, wrong ones between 0.35
and 0.9.

```sh
.venv/bin/cascode run --arm s1_only --skill skills/ticket-router --seeds 0-199 --policy noisy --out runs/tt-uncalibrated
```

Before it runs, the runner checks the skill against six contract tests. It then succeeds on 164 of 200 tickets
and routes 7 to the wrong team. Nothing stopped those 7: an uncalibrated gate trusts any confidence above its
default threshold.

## 5. Calibrate

Run on separate *dev* seeds, label every step with the oracle, and fit a calibration:

```sh
export CASCODE_CALIBRATION_KEY=...   # your own secret: calibrate signs the record with it, run trusts only signed ones
.venv/bin/cascode run --arm s1_only --skill skills/ticket-router --seeds 1000-4999 --workers 4 --policy noisy --out runs/tt-dev
.venv/bin/cascode label --skill skills/ticket-router runs/tt-dev
.venv/bin/cascode calibrate --skill skills/ticket-router runs/tt-dev
```

`calibration.json` now holds a threshold for each risk level. The threshold is a guarantee measured on
labels held back from the fit: above it, the error rate stays below the target (3% for `write`) at 95%
confidence. Here routing is allowed only at a confidence of 1.0 or more, which covers about a fifth of route
decisions.

Two things to know:

- **The bound needs data.** With 1,000 dev episodes instead of 4,000 the gate stays shut: from 108 held-back
  labels above the threshold, the upper bound on the error is 3.4%, above the 3% target. That isn't a bug: the
  gate is refusing to trust what it hasn't measured.
- **The calibration is bound to what it measured:** the model, the observer and the skill. Change any of them and
  it no longer applies until you calibrate again.
- **The calibration is yours, not the skill's.** Anyone who can write the skill folder could write a
  `calibration.json` that trusts everything, so a record found there is used only with `calibration.json.sig`,
  made with `CASCODE_CALIBRATION_KEY`. Without the key it is written but not used (`cascode sign-calibration FILE`
  signs one you have reviewed).

## 6. Run it calibrated, alone and with System 2

```sh
.venv/bin/cascode run --arm s1_only   --skill skills/ticket-router --seeds 0-199 --policy noisy --out runs/tt-calibrated
.venv/bin/cascode run --arm pair_step --skill skills/ticket-router --seeds 0-199 --policy noisy --out runs/tt-pair
```

| Run | Success | Wrong routes executed |
|---|---|---|
| System 1 alone, uncalibrated | 164/200 | 7 |
| System 1 alone, calibrated | 100/200 | 0 (the rest handed over) |
| Calibrated, System 2 takes what System 1 hands over (`pair_step`) | 190/200 | 0 |

That is the point of the harness. Calibration turns a fast model that is sometimes wrong into one that never acts
when it might be wrong. System 2 takes what it hands over, and success comes back without the errors. Offline,
System 2 is the oracle, so the third row is the ceiling. With a real System 2, its own mistakes count too.

## 7. Go live

Swap the stand-ins for real models: a local decision model for System 1, and Claude or any chat model for
System 2.

```sh
MODEL=<models>/pplx-decider-flash-v1.3-v4-noncausal-Q8_0.gguf scripts/serve-decider.sh &
.venv/bin/cascode run --arm pair_step --live --skill skills/ticket-router \
  --s1-wire systemone --s1-model http://127.0.0.1:8092 --s2-model claude-code/haiku --env-file .env \
  --seeds 1000-1999 --out runs/tt-live-dev
```

Then label, calibrate and test as in steps 5 and 6. The calibration from the noisy stand-in doesn't carry over:
it is bound to its model.

## 8. Use the skill outside the runner

Your application can ask for decisions itself instead of letting the runner drive an environment. This needs the
decision model from step 7 running:

```sh
.venv/bin/cascode serve --skill skills/ticket-router --arm s1_only      # add --s2-model ... for the pair
curl -s localhost:8095/v1/s1/decide -H 'content-type: application/json' -d '{
  "goal": "Route ticket T-1 to the team that can resolve it.",
  "raw": {"text": "Ticket T-1 (email): I was charged twice.", "fields": {"ticket_id": "T-1", "status": "open"},
          "candidates": {"team": ["billing", "shipping", "account"]}}}'
```

The reply says who decided (`s1` or `s2`), the action and its confidence, or `held` when a person should
decide; `probabilities` is the decision model's own spread over the actions, before any calibration offset. The service only decides; your application acts. Post what turned out to be right to `/v1/s1/outcome`.
Those outcomes become labels, so a skill in production keeps measuring itself. An agent can do the same over MCP:
`cascode mcp --skills skills` offers `decide`, `record_outcome` and `refit`.

## Where next

- Your own environment: copy `examples/ticket-triage`, change the world, the oracle and the sealed map, and
  rename the entry point.
- An oracle with more than one right path: give your `EnvKit` its own `labeler`. The default labels any move off
  the oracle's single plan conservatively.
- The design behind all this: `s1-specs/README.md`, then `contracts.md` and `modules.md`.
