# Dual-Process Harness (s1pair)

Design lives in `s1-specs/` (README, contracts, harness-spec, skill-spec, research-world-modeler).
The original design is `s1-specs-bundle.zip`; each spec ends with "Changes" sections recording what
building and measuring changed. Run instructions and results: `README.md`.

## Start here (next session)

Done: M0-M4 offline, M3 trust, live calibration, M4 pilot. Local Flash v1.3 served correctly scores
100/100 on the order desk, so the order desk no longer separates the arms. **Now: M9 with BabyAI**
(from BALROG). The decisions and the verified API are in harness-spec "Changes on 2026-12-03 (M9
decided ...)". Build in this order:

1. Environment adapter for BabyAI (`BabyAI-MixedTrainLocal-v0`, seeds; MiniGrid fork
   `git+https://github.com/BartekCupial/Minigrid.git`; try the project venv on 3.12, else run it in a
   subprocess using `~/user_data/envs/.venv-babyai`). Probe: `scripts/m9/babyai_probe.py`.
2. `skills/babyai/`: SKILL.md, observer (description lines → fields), 6 actions, eval cases.
3. Oracle labels by breadth-first search over `deepcopy(env.unwrapped)`. **Game label rule (decided): wrong = the step
   moves off every shortest path.** Success = reward > 0 (sealed evaluator).
4. `s1pair watch`: the grid as text per step with actor (System 1 or System 2), confidence, hint. The user wants to watch it play.
5. Arms: local Flash v1.3 alone, Haiku alone, the pairs; BALROG leaderboard (balrogai.com) as reference.

Later rungs: BALROG TextWorld, then a browser task that tests propose-then-select (the
discrete-action limit, harness-spec "Note on scope (2026-12-03)"). The user wants a write-up of what this
harness implies and enables, after there is a second environment to compare with.
Open: ε per risk level stays at the defaults for now; `p_choice` on uncalibrated levels
(M4 Changes item 10); calibration only knows the failure modes it has seen (M4 pilot item 2).

## Rules

- Tests are offline: `.venv/bin/pytest -q` (sockets blocked, no keys). Live runs are separate
  `s1pair run --live ...` commands, never part of pytest.
- SystemOneHarness is pinned at `e45a20d` and used as a library; do not fork or edit it.
- Reward, `goal_met`, labels and eval expectations never reach a decision state, packet or prompt.
- Items tagged [P] or [U] in the specs are proposals or unverified: flag what turns out wrong in the
  spec's Changes section instead of working around it silently.
- Verify at the source (Hugging Face API, the code, vendor docs) before saying something is
  unavailable or unsupported.
- Never print the values in `.env` (only key names). Git is local only (no remote); commit when asked.
- Scope frozen until prerequisites exist: OpenEnv (dropped), c0 duplication, manifest staleness,
  trigger layer 3, the ladder, GEPA.

## Local models

- Decision models: `MODEL=<gguf> scripts/serve-decider.sh` serves `/v1/systemone` on port 8092;
  use `--s1-wire systemone --s1-model http://127.0.0.1:8092`. GGUFs in `~/user_data/models/`
  (`pplx-decider-flash-v1.3-v4-noncausal-Q8_0.gguf`, see `scripts/decider-v13-gguf/`; v1.2 retired), converted with
  `~/llama.cpp/.venv-convert`. GTX 1070: ~1.4 s per decision with lazy questions.
- Stop a server by PID: `kill $(pgrep -x llama-server)`. Do not use `pkill -f` with a pattern that
  appears in the same command line (it kills its own shell).
- System 2 on the user's Claude plan: `--s2-model claude-code/haiku`.
