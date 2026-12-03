# Dual-Process Harness (s1pair)

Design lives in `s1-specs/` (README, contracts, harness-spec, skill-spec, research-world-modeler).
The original design is `s1-specs-bundle.zip`; each spec ends with "Changes" sections recording what
building and measuring changed. Run instructions and results: `README.md`.

## Start here (next session)

1. **M3: labels, calibration, audit, novelty** (harness-spec §4 and §11 M3). Its acceptance criteria
   are the checklist. Decide first, with the user, contracts open question 1 / harness-spec open
   question 13: does the gate threshold `confidence` or `probabilities[choice]`? (For Perplexity
   Deciders and llama.cpp, `confidence = (p_best - 1/n) / (1 - 1/n)`, not P(choice).)
2. **M4: the experiment** (§10, §11 M4): all four arms × a threshold grid, offline first, then live.
   This answers the original question: does pairing System 1 with System 2 beat either alone, at
   what cost, with calibrated trust.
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
