# Cascode (the Dual-Process Harness, cascode)

Name decided by the user on 2026-12-08: **Cascode** (a cascode is a two-stage amplifier, a fast stage feeding
a stable one; also cascade + code). Package, CLI, settings (`CASCODE_*`) and skill keys were renamed on 2026-12-08 (a hard cut, no aliases); the folder keeps its old name.

Design lives in `s1-specs/` (README, contracts, harness-spec, skill-spec, research-world-modeler).
The original design is `s1-specs-bundle.zip`; each spec ends with "Changes" sections recording what
building and measuring changed. Run instructions and results: `README.md`.

## Start here (end of 2026-12-09, read first; stay on this list, do not get carried away)

**The user's aim:** finish this as a harness others can use, shaped right, then dogfood base Substrate in a fresh copy (no development
memories) and build the voice agent from inside it. Before that, Cascode must run on a configurable loop. Keep to the list below.

**State (all commits local; nothing pushed or merged; the user decides):**
- This repo, `main`, 384 quick tests pass: emulator env `cascode/envs/retro.py`; `core/cascade.py` (tiers, nesting, `NoTierAnswered`),
  `core/situation.py` (situations, `Ledger`, `SituationRouter`), `core/tiers.py` (`ExactCache`), `core/store.py` (`MemoryStore`, `WireStore`),
  `core/compose.py` (`first`, `guard`, `describe`, `config_hash`, `load_profile`: a cascade as plain Python), `calibration/ledger.py` +
  `cascode ledger`, `workflow.py` (engine-free stages, `stage-run.v1`; `s1-specs/stages.md`), c0 steps gained optional `tier`, `situation`.
- graphboard (`../graphboard`), branch `engine-wire`, commit `bae80e8`: `enginewire.py`, `POST /engine/<graph>/v1/<op>`, `get_node`, `ancestors`;
  111 tests pass; the Postgres engine tests are skipped, so its Postgres `get_node`/`ancestors` have never run.
- Substrate (`../Substrate`), branch `pins-run-from-repos`, commit `eeb7eef`: S-230, `start.sh` runs pinned commits (Morphogen, graphboard,
  Cascode) exported into `.state`. `docs/composition.md` there is the user's, untracked: leave it. Its DECISIONS need a row when Postgres returns (S-228 removed it).
- Design docs written today: `docs/integrations/graphboard-boundary.md` (who owns what, the wire, pgGraph/pgContext/AGE/Polygres),
  `s1-specs/fast-path-operations.md` (16 families of fast-path query, backend pick, loop configuration), `s1-specs/stages.md`,
  plan §6a (vision not RAM), §6b (questions as operations).

**Decisions made with the user (record, do not reopen):** Postgres is the store (base: upstream 17 + pgvector in a Containerfile Substrate owns; pgGraph, pgContext,
AGE, `pg_trgm` added behind the wire only once measured); the wire is a small contract and the engine is behind it; `Files` stays a possible backend (needs an encoder);
a cascade is composed in a plain Python profile file (about a microsecond per decision), the profile is trusted host code, never a skill's or System 2's;
the outer loop is stages (Python function or command, optional files, no shell) run by any engine; the voice agent is built in base Substrate by the user, not here;
the paper is Cascode with its techniques as parts of one claim (call rate falling as a skill compiles); the standard gets its own repo later, from these notes.

**Engine preferences (findings 2026-12-09; vendor and search material, verify at source):** no workflow engine is chosen. Prefect (Apache-2.0, 3.9.6, very active, Python >=3.11,
heavy dependencies, server DB SQLite default and "testing only", Postgres for real use, `amplitude-analytics` in its dependencies, so check telemetry and disable before use) is the user's
most promising first engine, as an optional extra. DBOS Transact (a library, state in Postgres, `@DBOS.step`/`@DBOS.workflow`, durable queues and scheduling, no server) is the tighter
fit for "Postgres is the only service". Temporal needs a cluster; Dagster forces assets (Prefect agreed to acquire it, July 2026, unconfirmed). Nothing was installed. Stages never import an engine.

**Work still to do, in this order (ask before downloads, pushes, merges):**
1. ~~Runner takes `--profile FILE`~~ done 2026-12-09 (`a35516e`): `describe()` and `config_hash` in traces and summary; `BoundTo.cascade_hash` binds the calibration.
2. ~~Calibration refinement and feedback types~~ done (`007f125`, `c823d03`, and the standalone `fit.py`): `choose_threshold(refine=True)`, `fit.widest`, `calibration/feedback.py`
   (`feedback` on `/v1/s1/outcome`; a rephrase writes no label). The user chose that graphboard **imports** `cascode.calibration.fit` (pure Python, loads without pydantic/httpx; a test guards it):
   graphboard branch `calibration-from-cascode` (`5a217ac`, 111 tests); Substrate branch `graphboard-imports-cascode` (`496edde`, `start.sh` sets `PYTHONPATH`). Unmerged; Substrate's pin of graphboard moves when the user merges.
3. ~~Postgres~~ done: image pulled (`pgvector/pgvector:0.8.7-pg17-bookworm`), graphboard's whole suite ran on it, 111 pass none skipped; `deploy/postgres/Containerfile` and row S-231 in Substrate (same branch, `deb68d3`).
   Not done: a compose service for it (when `start.sh` needs the database).
5a. (2026-12-09, started before 4 on the user's go-ahead; recommendation: the curve is the claim, the trigger is plumbing) `NearestCase` (kNN tier), `Abstain` (last tier of a gated cascade: zero confidence, the gate refuses, System 2 is asked) and `scripts/curve_pet.py`
   (offline replay on PET: recorded decider, **ideal gold teacher as System 2**, ledger-routed cascade with a `Shadow` scaffold that collects the evidence a gated tier needs). First findings, 570 headline spans: the model alone has no safe region at 3, 10 or 15%
   (about 27% wrong), so its System 2 call rate is 1.0; no tier switches on at a 10 or 20% target (kNN answered 62 times, 9 wrong; the exact cache 46 times, 17 wrong, because the doclabel observation has no offsets, so the same span text twice
   in a line is one state with two golds). With a real embedder (embeddinggemma-300M, `~/.lmstudio/models/ggml-org/`, served by `llama-server --embeddings --pooling mean --port 8093`; vectors cached in `runs/embeddings-cache`)
   the span alone beats the line with the span marked (whole-line vectors are all alike): at cosine 0.99 the kNN tier answered 128 times, 17 wrong; with a 20% ledger target it switches on at episode 519 of 570 and System 2's call rate in the
   last window is 0.81 (1.0 before). **On all 1786 PET spans (`--corpus ceiling --embed-text span --knn-similarity 0.99 --ledger-target 0.20 --min-n 40`, window 180): the model alone 1.00 throughout; the cascade 1.00 for 360 episodes, kNN switches on
   at episode 379, then 0.74, 0.73, 0.74, 0.67, 0.71, 0.59, 0.57, 0.57; the kNN answers accepted had 6.5% error overall (ledger: kNN 482 right 33 wrong; model 1439/347; exact cache 37/17).** The headline shape, with the ideal gold teacher, one seed, recorded
   System 1. Not yet a `results/` row: needs seeds, a non-gold teacher (NIM) and `scripts/collect_results.py`. Next: tau2-retail, an offsets marker in the doclabel observation.
5b. (2026-12-09) Model roles in Substrate's `.env` (S-232, Substrate): AGENT_MODEL (GLM-5.3 Flash), AGENT_SMALL_MODEL, SYSTEM2_MODEL, JUDGE_MODELS. **System 1 is a decision model, never a chat LLM** (the user: chat LLMs "can't compete").
   `scripts/model_sweep.py` sweeps decision models only on PET dev spans: the local `pplx-decider-flash-v1.3` through the gateway, 200 spans: 177 answered, 13.0% wrong (95% bound 18.7%), 23 abstained, median 607 ms. NIM lists
   `perplexity-ai/pplx-decider-v1.3` on `POST integrate.api.nvidia.com/v1/decisions` and `/v1/systemone` (not the chat route): the route and the model exist and the key authenticates, but every body gets 422 "input rejected by content safety screening" (tried 2026-12-09; the earlier 401 was a bad key read). Chat LLMs (System 2, agent, skill writer) need a text-quality test, not this one. Idea, untested: choose a model per skill by measured error on its held-out set (cheapest within target),
   benchmarks only to shortlist; a skill-writing role with a short context and the strongest model.
4. Compile trigger: a Postgres trigger on a ledger count crossing its bound emits an `event.v1` line; Morphogen's rules route it (the first reactive piece).
5. Exact-cache and a kNN tier measured on PET (graphboard's `pet_export.py` feeds `envs/doclabel.py`) and tau2-retail: the headline curve (System 2 call rate over episodes).
6. The blank `scripts/start.sh` conversation (the user's dogfood); a dogfood `CLAUDE.md` template in Substrate (start blank, never edit Substrate code, write friction to a file, which models);
   a gateway caller for Claude Code (`dogfood:claude-code`, NIM only; Bifrost's `/anthropic` route is unverified here).
7. Then: engine adapters (scratch install first), the HTTP stage executor, output schemas, the ledger from Morphogen's evidence records (idea).
8. Measure and note: pgvector vs pgContext, pgGraph vs recursive SQL, incremental views (pg_ivm) for continuous patterns.

**Parked (proposals only):** emulator and Mario agent (vision, a sealed RAM check; the user, 2026-12-10, suggests Cactus Compute's Mirage as the vision model: 51M parameters, 22 MB, Apache-2.0, detection/OCR/masks/structured decisions in one pass, vendor numbers only, untested on game pixels: measure its detections against the sealed RAM before relying on it), questions as operations (§6b), the voice assistant (Substrate), `race`/`vote`/`speculate`/`defer` composition,
the claims-and-evidence inventory for the paper, `../system1-skills` (the user deletes it; its schemas and patch are saved here).

**Rules in force:** tests offline; never print `.env` values; no label or reward reaches a decision; a profile or stage definition comes from the operator; fix bugs in sibling repos on a branch with a test and
say so (user, 2026-12-09); the other agents' uncommitted work is left alone; record the user's words in decisions.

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
