# Cascode (the Dual-Process Harness, cascode)

Name decided by the user on 2026-12-08: **Cascode** (a cascode is a two-stage amplifier, a fast stage feeding
a stable one; also cascade + code). Package, CLI, settings (`CASCODE_*`) and skill keys were renamed on 2026-12-08 (a hard cut, no aliases); the folder keeps its old name.

Design lives in `s1-specs/` (README, contracts, harness-spec, skill-spec, research-world-modeler).
The original design is `s1-specs-bundle.zip`; each spec ends with "Changes" sections recording what
building and measuring changed. Run instructions and results: `README.md`.

## Start here (2026-12-09 addendum, read first)

- Decided with the user 2026-12-09: finish the harness for graphboard before new territory. Boundary and what graphboard
  needs, in order: `docs/integrations/graphboard-boundary.md` (tiers, the calibration refinement, one blank `start.sh`).
- Done 2026-12-09: Substrate `start.sh` runs the pinned commits (S-230, branch `pins-run-from-repos`, staged, not
  committed); `cascode/envs/retro.py` (generic emulator, pixels and buttons, vision not RAM; plan §6a, §6b) with its
  tests; the saved schemas in `schemas/`. Nothing of this is committed yet.
- Parked as proposals: Mario/emulator agent (plan §6a), questions as operations (§6b), a voice assistant, which is to be Substrate's first agent
  configuration (graphboard as its store; this repo and the paper cite it as an example); the cascade and the compile steps are
  configured, not coded (boundary doc). `../system1-skills` is the standard's own repo to be (the user creates the
  GitHub repo); the paper comes before the standard is revised.

## Start here (earlier, 2026-12-08)

**Morning of 2026-12-09, read first.** State at the end of 2026-12-08:
- This repo is on GitHub (`OpenReplicant/Cascode`, public, `origin`); renamed from s1pair everywhere (hard cut).
  388 tests pass. Substrate PR #35 (the ship cut and overhaul, S-223 to S-229) and Graphboard PR #1 (the rename)
  wait for the user's merge.
- The gateway works (Bifrost on SQLite, admin login in Substrate's `.env`); the `cascode:decide` key reaches NIM.
  The decider container is stopped (the GPU is the user's); `podman start substrate-decider-1` when needed.
- `../system1-skills` has no remote: bring it into this repo as `standard/` with its history (the user wants the
  folder gone; nothing may be lost: its standard text, schemas, evals, 16 commits, 3 uncommitted changes), then
  the user deletes the folder.
- Next for Substrate, in order: (1) merge #35 and Graphboard #1; (2) one blank `scripts/start.sh` conversation
  end to end (map, grow a skill through Cascode, Morphogen judges a change); never run yet; (3) `start.sh` takes
  graphboard and Cascode from `repos.yaml` pins, not `../`; (4) Substrate's `docs/composition.md` decisions;
  (5) a canary in the run monitor (abort when the first episodes go unscored); (6) τ² baseline with the NIM
  judges (tau2-retail Changes 20), then Mario (plan §6a).
- τ²'s judges now run on NIM (`CASCODE_TAU2_JUDGE`); every τ² result before 2026-12-08 was capped (Changes 20).

**Current (2026-12-08): Morphogen's improve loop drives the harness's cells.** Read
`docs/integrations/morphogen-live-monitor.md` (its Changes sections) first.
- The run monitor writes `event.v1` lines to `<run>/events.jsonl`; `morphogen improve --events FILE --rules
  docs/integrations/morphogen-events-rules.yaml` routes them to a cell and, where the cell approves `worker`, an
  agent writes the fix, a probe checks it, the judge rules. Merging stays the user's.
- Judged cells in `catalog-info.yaml`: `doclabel-skill`, `cascode-harness` (offline BabyAI health; passed a
  worker fix on 40 held-out seeds, failed it on 10), `tau2-retail-skill` (live; the reward is replayed by τ²'s own
  evaluator in `scripts/morphogen/tau2_score.py`). Held-out sets and `run.env` live in
  `~/.local/share/cascode-morphogen/` and the git-ignored `morphogen.local.yaml`.
- Live runs without the gateway: stop `substrate-decider-1` (`podman stop`), serve the
  decider directly on 8092, and restore the container afterwards. Export `CASCODE_TAU2_PYTHON` for the τ² scorer.
- Next: the base's τ² solved rate (first measure); System 1 choosing a write before the confirmation turn (tau2-retail Changes 18).

History, M0 onward: M0-M4 offline, M3 trust, live calibration, M4 pilot. Local Flash v1.3 served correctly scores
100/100 on the order desk, so the order desk no longer separates the arms. **Now: M9 with BabyAI**
(from BALROG). The decisions and the verified API are in harness-spec "Changes on 2026-12-03 (M9
decided ...)". Build in this order:

1. ~~Environment adapter~~ done: `cascode/envs/babyai.py` (extra `babyai`, runs in the project venv on
   3.12) and the search oracle `cascode/evaluator/babyai_oracle.py`, 50/50 test seeds solved. See
   harness-spec "Changes on 2026-12-03 (M9 step 1 ...)" (BALROG uses `num_dists: 0`; 64 or 128 steps).
2. ~~`skills/babyai/`~~ done; runner made per-environment (`cascode/experiment/envkit.py`). Haiku alone on test
   seeds 0-49: `runs/m9-babyai-haiku-test`. Big picture (the user wants to build it next): `s1-specs/architecture.md`.
3. Oracle labels by breadth-first search over `deepcopy(env.unwrapped)`. **Game label rule (decided): wrong = the step
   moves off every shortest path.** Success = reward > 0 (sealed evaluator).
4. `cascode watch`: the grid as text per step with actor (System 1 or System 2), confidence, hint. The user wants to watch it play.
5. Arms: local Flash v1.3 alone, Haiku alone, the pairs; BALROG leaderboard (balrogai.com) as reference.

**The plan (2026-12-06): `s1-specs/plan.md`; its §0 (2026-12-07) sets scope: core, next, research parked.** Feedback and graders: `s1-specs/feedback.md`. This harness is the measured test bed for System 1 skills
among the neighbours in `../` (system1-skills standard, MetaSoar, Morphogen as judge, Substrate). Headline:
System 2 call rate over episodes as a skill compiles itself (cascade: cache, rules, kNN, decision model,
System 2). Build order and the user's open decisions are in its sections 7-8; it overrides the list above
where they differ.

Module contracts (`s1-specs/modules.md`): `cascode/core/` replaced SystemOneHarness, which is removed (2026-12-07;
frozen goldens in `tests/fixtures/parity/` remain). Next there: modules.md §9 departures, then the profile.

Later (noted 2026-12-03, not now): a localhost proxy that serves Claude Code (Agent SDK, the user's plan)
as an Anthropic `/v1/messages` or OpenAI chat endpoint, so BALROG's own evaluator runs unmodified
(`client_name: claude` + `ANTHROPIC_BASE_URL`, or `vllm` + `base_url`). Still flattens messages to one
prompt. See harness-spec "Changes ... M9 step 2" item 8.

Later rungs: BALROG TextWorld, then a browser task that tests propose-then-select (the
discrete-action limit, harness-spec "Note on scope (2026-12-03)"). The user wants a write-up of what this
harness implies and enables, after there is a second environment to compare with.
Open: ε per risk level stays at the defaults for now; `p_choice` on uncalibrated levels
(M4 Changes item 10); calibration only knows the failure modes it has seen (M4 pilot item 2).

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
- Never print the values in `.env` (only key names). Git is local only (no remote); commit when asked.
- Scope frozen until prerequisites exist: OpenEnv (dropped; plan.md decision 2 proposes it at the edge only),
  c0 duplication, manifest staleness (plan.md decision 3), the ladder. Trigger layer 3 was unfrozen
  by the user on 2026-12-08 (plan §2c "Skill triggering"): stage 1 hook built; stage 2 must be benchmarked first. GEPA is no longer
  frozen on its own: it is one generator behind the judge (plan.md section 5).
- Generate and judge are separate procedures (the user, 2026-12-06). Morphogen is the full MAPE-K system
  around a cell (the user, 2026-12-08): Improver (monitor, analyse, plan, execute), Adversary and a segregated,
  deterministic Judge, each its own user. This harness and any coding agent generate (as or for the Improver);
  only the Judge grades; the objective is a person's. Nothing here may grade its own output. Substrate is the
  package that wires Morphogen, graphboard and the agents into one stack (architecture §10).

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
