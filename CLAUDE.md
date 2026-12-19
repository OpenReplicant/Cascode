# Cascode (the Dual-Process Harness, cascode)

Name decided by the user on 2026-12-08: **Cascode** (a cascode is a two-stage amplifier, a fast stage feeding
a stable one; also cascade + code). Package, CLI, settings (`CASCODE_*`) and skill keys were renamed on 2026-12-08 (a hard cut, no aliases); the folder keeps its old name.

Design lives in `s1-specs/` (README, contracts, harness-spec, skill-spec, research-world-modeler).
The original design is `s1-specs-bundle.zip`; each spec ends with "Changes" sections recording what
building and measuring changed. Run instructions and results: `README.md`.

## Re-plan (2026-12-19)

Cascode is being rebuilt as the cascading agent loop in Elixir, a library (`lib/`, `mix test`), under the
OpenReplicant re-plan (Substrate `docs/replan-2026-12-18.md`, where the build stands: `docs/replan-handoff.md`).
Pete, 2026-12-19: "cascode is the cascading agent loop"; supervision, placement and proxies are Morphogen's. The
Python below is the reference for replay checks and is kept at the tag `archive/python-1`.

## Start here (2026-12-10; read first; the older notes are in `docs/claude-md-history-2026-12-10.md`)

**Aim:** finish Cascode as a harness others can use, then the user dogfoods base Substrate in a fresh copy, talking to a blank agent. **The dogfood is the user's conversation:
I fix the friction it exposes and do not drive it by hand or choose the agent's projects (the user, 2026-12-10).**

**State (counts checked 2026-12-12, pins 2026-12-17; all four repos have GitHub remotes under OpenReplicant; the user merges; `git status`/`git log` are the truth when this disagrees):**
- Cascode `main` (this repo; `2012757` on 2026-12-12), 395 tests pass and 8 skip (the quick run: 370 pass in about 20 s): the cascade (`core/`: tiers, `NearestCase`, `Abstain`, `ExactCache`, `SituationRouter`, `Ledger`), profiles (`--profile`, `config_hash`), calibration (`fit.py`, feedback types),
  `scripts/curve_pet.py`, `scripts/model_sweep.py`, `cascode/skillrun.py` + `scripts/morphogen/skill_score.py`, `new_skill` storing instructions once (`x-cascode.instructions`), a plugin whose hook finds `cascode` via `CASCODE_BIN`.
- graphboard (`../graphboard`) `main` (`4fbf519`), 119 tests: calibration from `cascode.calibration.fit` (imported lazily; graphboard runs without Cascode), a plugin, `skills/concepts`, the memory pack's `hypothesis` type. `docs/librarian-proposal-2026-12-10.md` is a proposal.
- Substrate (`../substrate`) `main` (`7f0de21` on 2026-12-17): `repos.yaml` pins cascode `01194c4`, graphboard `524754c`, morphogen `6c4ab59`; `scripts/start.sh` (`SUBSTRATE_DRY=1` prepares and prints) gives the agent the cascode and morphogen MCP servers and four plugins
  (Cascode, Morphogen, the dogfood instructions, graphboard's concepts skill); its tests check the pins.
- Morphogen (`../morphogen`) `main` is `6c4ab59` (2026-12-17), the commit Substrate pins. Tests: `uv run --extra optuna --extra gepa python -m unittest discover -s tests -t .` (369 passed on 2026-12-10; not rerun since).

**Decisions made with the user (record, do not reopen):** Cognee is the memory engine and Postgres is not required (Substrate S-246, S-247, 2026-12-12; this replaced "Postgres is the store"; `WireStore` is gone);
a cascade is composed in a plain Python profile (trusted host code, never a skill's or System 2's); the outer loop is stages run by any engine (none chosen; Prefect is the first candidate, DBOS the tighter fit); System 1 is a decision model,
never a chat LLM (the user: chat LLMs "can't compete"; use the local decider when NIM's is unavailable: NIM's `/v1/decisions` rejects every body with 422); the judge is segregated and deterministic and the agent never grades or merges its own change;
the voice agent and the Mario agent are built by the user and the agent in Substrate, not here; the paper is Cascode with its techniques as parts of one claim (call rate falling as a skill compiles).
*Current direction, 2026-12-17 (Substrate S-308):* Cascode is the loop every agent runs, Substrate's BDI agent and Morphogen's keeper (its watcher) alike, and neither forks it;
it gains the window and the Cognee environment from graphboard, a deliberation environment (adopt, drop or switch an intention), System 2 following along between cycles,
provisional changes (a worker's change takes effect at once and is undone if Morphogen's judge refuses it), log mining as System 1 learning, and voice templates as a System 1 tier.

**What the 2026-12-09/10 loop test showed (a smoke test I drove by hand, so it tested me more than Substrate):** a blank GLM agent grew a skill; Morphogen measured and judged it; the judge passes a real improvement (a swapped control: 33.0% to 8.5% wrong, p~0)
and refuses non-improvements (two candidates, one mine, one the agent's, neither helped). Friction found and fixed: no CLAUDE.md loads; the double instruction text; Morphogen looked at the wrong folder; probes outran the MCP timeout. Still open (Opus review, 2026-12-10):
- the judge's separation from the agent must be enforced by the operating system (a separate user or container), not by deny rules; "bypass permissions" is not a safe default without it;
- a cap on judge calls per cell and a stated minimum detectable effect; async probes (submit, poll, fetch) rather than a long tool call;
- a candidate that changes nothing the decider receives should be rejected as invalid (a Morphogen change);
- the call-rate curve is close to a semantic cache graded against its own teacher: it needs random audit escalations and gold-scored error beside every curve, seeds, a non-gold System 2, `collect_results.py` and a `REPRODUCE.md` row before it is citable (PET, one seed, ideal gold teacher: 1.00 falls to 0.57; kNN answers 6.5% wrong).

**Done 2026-12-10 (with the user's go-ahead):** a four-repo audit and its fixes (`docs/worklist-2026-12-10.md`); graphboard, Cascode and Substrate merged to `main` (fast-forward) and Substrate's pins moved
(cascode `9052a0d`, graphboard `main` `9307e6d`; local commits fetched into `Substrate/repos/`, so push before a fresh clone); graphboard has a plugin, `skills/concepts` and a `hypothesis` type; the dead OpenRouter key removed;
Morphogen's old `stack/` notes deleted (their useful ideas are in graphboard `docs/librarian-proposal-2026-12-10.md`). Four proposals are in `s1-specs/plan.md` ("Proposals 2026-12-10").

**Waiting on the user:** the permission default for the agent; whether the agent drafts a Morphogen cell and a tool on the judge's side builds the splits.

**Work list, in order (ask before downloads, pushes, merges):** (1) a real conversation with the blank agent, then fix what it hits; (2) the open items above, in the order the user picks; (3) the compile trigger (a Postgres trigger on a ledger count
emitting an `event.v1` line); (4) the call-rate curve made citable, then tau2-retail; (5) engine adapters, the HTTP stage executor, output schemas; (6) measure pgvector vs pgContext, pgGraph vs recursive SQL.

**Parked (proposals only):** the emulator and Mario agent (the user dropped my vision-model and embedding suggestions: the agent chooses how to build it; it sees pixels, never RAM, and the user's ROM is never committed), questions as operations (plan §6b),
the voice assistant (Substrate), `race`/`vote`/`speculate`/`defer` composition, the claims-and-evidence inventory for the paper, `../system1-skills` (the user deletes it; its schemas and patch are saved here).

**Rules in force:** tests offline; never print `.env` values; no label or reward reaches a decision; a profile or stage definition comes from the operator; fix bugs in sibling repos on a branch with a test and say so; other agents' uncommitted work is left alone;
record the user's words in decisions; long runs must be watched while they run (stream progress, check early), not started and left.

## Rules

- Tests are offline: `.venv/bin/pytest -q` (sockets blocked, no keys; `-m "not slow"` for the quick check). Live runs are separate
  `cascode run --live ...` commands, never part of pytest.
- SystemOneHarness is removed (2026-12-07). Do not reintroduce it; `cascode/core/` is the implementation.
- Every result the paper may cite: run it, then `scripts/collect_results.py <run>` into `results/`, and give it a
  row in `REPRODUCE.md`. MIT licensed (the user, 2026-12-07).
- Reward, `goal_met`, labels and eval expectations never reach a decision state, packet or prompt.
- Items tagged [P] or [U] in the specs are proposals or unverified: flag what turns out wrong in the
  spec's Changes section instead of working around it silently.
- Verify at the source (Hugging Face API, the code, vendor docs) before saying something is
  unavailable or unsupported.
- Never print the values in `.env` (only key names). Commit when asked; pushing is the user's (remotes exist on GitHub).
- Scope frozen until prerequisites exist: OpenEnv (dropped; plan.md decision 2 proposes it at the edge only),
  c0 duplication, manifest staleness (plan.md decision 3), the ladder. Trigger layer 3 was unfrozen
  by the user on 2026-12-08 (plan §2c "Skill triggering"): stage 1 hook built; stage 2 must be benchmarked first. GEPA is no longer
  frozen on its own: it is one generator behind the judge (plan.md section 5).
- Generate and judge are separate procedures (the user, 2026-12-06). Every agent runs the same MAPE-K loop at
  its own level; Morphogen is the judge plus practice scoring and proposes nothing (the user, Substrate S-242,
  2026-12-12; supersedes "Morphogen is the full MAPE-K system", 2026-12-08). This harness, any agent, a
  specialist or an optimizer proposes; only the Judge grades; what better means is a person's. Nothing here may
  grade its own output. Substrate wires the parts and is home to the manager, the agent a person talks to
  (S-239; architecture §10).
  *Current direction, 2026-12-17 (Substrate S-308; qualifies the S-242 line above):* Morphogen has two halves, a frozen
  judge in a forge's CI that decides which changes are kept and a keeper on the machine (a watcher built on Cascode,
  with an Elixir orchestrator) that deploys what the judge signed and rolls back what fails. It still writes no code:
  workers of the user's choice do. Generate and judge stay separate, and nothing here grades its own output.

## Local models

- Decision models: `MODEL=<gguf> scripts/serve-decider.sh` serves `/v1/systemone` on port 8092;
  use `--s1-wire systemone --s1-model http://127.0.0.1:8092`. GGUFs in `~/user_data/models/`
  (`pplx-decider-flash-v1.3-v4-noncausal-Q8_0.gguf`, see `scripts/decider-v13-gguf/`; v1.2 retired), converted with
  `~/llama.cpp/.venv-convert`. GTX 1070: ~1.4 s per decision with lazy questions.
- Stop a server by PID: `kill $(pgrep -x llama-server)`. Do not use `pkill -f` with a pattern that
  appears in the same command line (it kills its own shell).
- System 2 on the user's Claude plan: `--s2-model claude-code/haiku`. Needs `CLAUDE_CODE_OAUTH_TOKEN` (from
  `claude setup-token`) in `.env` and `--env-file .env`: calls run with an empty config dir and working dir so
  no memory, email, connectors or project path reach the prompt (harness-spec "Changes ... M9 step 2" items 10-11).
