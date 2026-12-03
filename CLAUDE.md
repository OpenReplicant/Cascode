# Dual-Process Harness (s1pair)

Design lives in `s1-specs/` (README, contracts, harness-spec, skill-spec, research-world-modeler).
The original design is `s1-specs-bundle.zip`; each spec ends with "Changes" sections recording what
building and measuring changed. Run instructions and results: `README.md`.

## Start here (next session)

M3 (labels, calibration, audit, novelty) is built; see harness-spec "Changes on 2026-12-03 (M3)".
Gate score decided for c0: record both, calibrate on whichever of `confidence` / `probabilities[choice]`
has the lower held-out ECE.

1. **Calibrations:** `skills/order-desk/system1/calibration.json` is bound to local Flash v1.3
   (dev seeds 1000-1199). Other System 1 models need a dev-seed live run, then `s1pair label` and
   `s1pair calibrate`. Open: harness-spec Changes M4 item 10 (`p_choice` also moves uncalibrated levels).
2. **M4 live.** Pilot done (harness-spec Changes "M4 live pilot"): Flash v1.3 + Haiku `pair_step` at
   ε 0.01 is 50/50 with 87% fewer Haiku calls than `s2_only`. Next: the full run (100 seeds, ≥ 8
   points; add a raw-threshold sweep) and the open calibration-coverage problem (item 2 there).
   ε stays at the defaults (destructive 0.005) for now (the user, 2026-12-03).
3. Only then **M5 workspaces** (§6.2: streams, store, buffer, digesters). Its open questions W2,
   W5-W12 are the user's to settle. `features:` and `watchers:` in `system1/` would be a deliberate
   skill-format v0.1 change, not something that creeps in.

Local Decider Flash v1.3 is the local System 1. Serve `pplx-decider-flash-v1.3-v4-noncausal-Q8_0.gguf`
(its own prompt and noncausal attention, built by `scripts/decider-v13-gguf/`): test seeds
100/100. The plain conversion (v1 prompt, causal) scores 86. M9 should test the discrete-action
assumption (harness-spec "Note on scope (2026-12-03)"). v1.2 is
retired (the user, 2026-12-03): its runs and calibration stay on record, but don't use it for new runs.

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
