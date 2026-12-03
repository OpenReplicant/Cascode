# Dual-Process Harness (s1pair)

Design lives in `s1-specs/` (README, contracts, harness-spec, skill-spec, research-world-modeler).
The original design is `s1-specs-bundle.zip`; each spec ends with "Changes" sections recording what
building and measuring changed. Run instructions and results: `README.md`.

## Start here (next session)

M3 (labels, calibration, audit, novelty) is built; see harness-spec "Changes on 2026-12-03 (M3)".
Gate score decided for c0: record both, calibrate on whichever of `confidence` / `probabilities[choice]`
has the lower held-out ECE.

1. **Calibrations:** local Flash v1.2 is calibrated (`skills/order-desk/system1/calibration.json`;
   test seeds: 78 successes, 0 confident errors vs 80 and 11 uncalibrated). Other System 1 models need
   a dev-seed (1000-1199) live run, then `s1pair label` and `s1pair calibrate`.
2. **M4 live** (offline is built: `s1pair experiment`, raw-threshold or `--calibrate-from` ε sweep).
   The live run needs the user's go-ahead on budget (Claude plan calls for System 2, GPU hours).
   This answers the original question: does pairing System 1 with System 2 beat either alone, at
   what cost, with calibrated trust. Destructive thresholds at ε 0.005 need ≥ 765 clean labels to be
   reachable (Changes item 3); settle open question 5 (who sets ε) with the user.
3. Only then **M5 workspaces** (§6.2: streams, store, buffer, digesters). Its open questions W2,
   W5-W12 are the user's to settle. `features:` and `watchers:` in `system1/` would be a deliberate
   skill-format v0.1 change, not something that creeps in.

Also pending: the 100-seed run of local Decider Flash v1.3 (command in README).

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
  (`pplx-decider-flash-v1.2-Q8_0.gguf`, `pplx-decider-flash-v1.3-Q8_0.gguf`), converted with
  `~/llama.cpp/.venv-convert`. GTX 1070: ~1.4 s per decision with lazy questions.
- Stop a server by PID: `kill $(pgrep -x llama-server)`. Do not use `pkill -f` with a pattern that
  appears in the same command line (it kills its own shell).
- System 2 on the user's Claude plan: `--s2-model claude-code/haiku`.
