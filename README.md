# s1pair: dual-process harness, milestones M0-M4 (M4 offline)

Design: `s1-specs/` (extracted from `s1-specs-bundle.zip`; amended where the build found the spec
wrong, see the "Changes" sections at the end of each file, latest "M3").

Own module contracts in `s1pair/core/` (`s1-specs/modules.md`): environment, action-space compiler, gate,
encoder, decision wire, trace. They replaced SystemOneHarness (`e45a20d`), which is now only the optional
`reference` extra for parity tests. `s1pair/loop/controller.py` is the loop.

## Offline (no keys, sockets blocked in tests)

```sh
uv venv .venv -p 3.12 && uv pip install -p .venv -e ".[dev,claude,babyai]"   # add ,reference for the parity tests
.venv/bin/pytest -q
.venv/bin/s1pair run --arm s1_only   --seeds 0-99 --policy perfect  --out runs/perfect
.venv/bin/s1pair run --arm pair_step --seeds 0-99 --host-policy sealed/host-policy.yaml --out runs/pair
.venv/bin/agentskills validate skills/order-desk   # the skills-ref validator's CLI name
```

Arms: `s1_only`, `s2_only`, `pair_step` (System 2 takes the refused step, System 1 resumes),
`pair_hint` (System 2 leaves a hint for N System 1 steps).

### Trust (M3)

```sh
.venv/bin/s1pair label runs/dev                 # oracle step labels -> runs/dev/evaluator/labels.jsonl
.venv/bin/s1pair calibrate runs/dev             # -> skills/order-desk/system1/calibration.json (bound_to the run's System 1)
.venv/bin/s1pair run ... --calibration auto     # default: use the skill's calibration.json only if bound to this run
.venv/bin/s1pair run ... --novelty-from runs/dev    # hand off states unlike the dev traces (reason novelty)
```

### Experiment (M4)

```sh
.venv/bin/s1pair experiment --seeds 0-19 --workers 4 --out runs/m4-offline     # noisy recorded S1, oracle S2
.venv/bin/s1pair experiment --live --s1-wire systemone --s1-model http://127.0.0.1:8092 \
    --s2-model claude-code/haiku --seeds 0-99 --out runs/m4-live                # 4 arms x 8 thresholds
```

Writes `report.json`, `report.md` and `curve.csv`. Offline System 2 costs $0, so compare costs only on live runs.

Audits: `audit: {rate: 0.05, seed: 0}` in the host policy (pair arms; destructive audits block).
Fit calibrations on dev seeds (1000-1199), never on the test seeds they are evaluated on. Each record
names the score it calibrates (`confidence` or `probabilities[choice]`, whichever had the lower
held-out ECE).

## Live runs (never part of pytest)

| System 1 (`--s1-wire`, `--s1-model`) | Binding |
|---|---|
| `decisions`, an OpenRouter decision model, e.g. `perplexity/pplx-decider-v1.3:free` (needs `OPENROUTER_API_KEY`, `--env-file .env`) | B1 |
| `systemone`, a local decision server's base URL, e.g. `http://127.0.0.1:8092` (llama.cpp `/v1/systemone`) | B1 |
| `local`, llama-server URL serving any GGUF, letter logprobs | B7 |
| `chat`, an OpenRouter chat model prompted into the decision contract | B6 |

| System 2 (`--s2-model`) | |
|---|---|
| `claude-code/haiku` or `claude-code/sonnet` | Claude through the Agent SDK, billed to your Claude plan (personal use) |
| an OpenRouter chat model id, e.g. `nvidia/nemotron-3.5-super-vl:free` | needs `OPENROUTER_API_KEY` |

```sh
# local Decider Flash on the GPU (GGUF converted with llama.cpp's convert_hf_to_gguf.py)
MODEL=~/user_data/models/pplx-decider-flash-v1.3-v4-noncausal-Q8_0.gguf scripts/serve-decider.sh &   # see scripts/serve-decider.sh
.venv/bin/s1pair run --arm pair_step --live --s1-wire systemone --s1-model http://127.0.0.1:8092 \
    --s2-model claude-code/haiku --host-policy sealed/host-policy.yaml --seeds 0-99 --out runs/pair-local
```

## Layout

| Path | What |
|---|---|
| `s1pair/contracts/` | c0 models (pydantic), hidden-key scan, JSON Schema export to `schemas/c0/` |
| `s1pair/envs/` | `SeededOrderDesk(seed)` (subclass of upstream `OrderWorkflow`) and `PublicView` |
| `s1pair/evaluator/` | sealed side: BFS oracle, step labeler, outcomes writer (the only code that calls `goal_met`) |
| `s1pair/calibration/` | isotonic fit, ECE, Wilson thresholds, the bound `calibration.json`, the calibrated gate |
| `s1pair/novelty.py` | novelty detector v0 (structural signature + 3-gram similarity to dev states) |
| `s1pair/skill/` | loader + staleness, triggers grammar, contract tests 1-6 |
| `s1pair/sandbox/` | observer child process (`python -I`, empty env, rlimits, audit hook) |
| `s1pair/loop/` | `PairController` (all four arms), host policy |
| `s1pair/bindings/` | B6 chat-as-decider, B7 letter logprobs, lazy questions wrapper |
| `s1pair/s2/` | System 2 clients: OpenRouter chat, Claude Agent SDK, scripted (tests) |
| `s1pair/experiment/` | recorded policies, runner, CLI wiring |
| `skills/order-desk/` | the first System 1 skill |
| `sealed/` | host-owned: sealed action map (contract test 2), host policy |
| `scripts/` | `serve-decider.sh`: a local decision model on llama-server |

## Results so far (order desk, test seeds 0-99)

| System 1 | System 2 | Success |
|---|---|---|
| Decider v1.3 (hosted, free) | none | 100 (0 confident errors) |
| Decider Flash v1.3 (hosted, free) | none | 97 (0 confident errors) |
| Decider Flash v1.2 (local, GTX 1070, ~1.4 s per decision) | none | 80 (every failure ends in a refusal, but 4 bad-address orders were partly picked/packed first: 11 confident errors) |
| Decider Flash v1.2 (local), calibrated on dev seeds 1000-1199 | none | 78 (0 confident errors) |
| Decider Flash v1.3 (local, v1 prompt, causal: llama.cpp's default conversion) | none | 86 (0 confident errors; all 14 failures are refusals) |
| **Decider Flash v1.3 (local, its own v4 prompt, noncausal; GTX 1070, ~1.5 s per decision)** | none | **100** (0 confident errors) |
| Flash v1.3 (local), calibrated at ε 0.01, 50 seeds | Haiku, `pair_step` | 50/50, 0.40 Haiku calls per episode (`s2_only`: 50/50, 3.06), 0 confident errors |
| none | Nemotron 3.5 Super VL (free) | 76 (24 failures were rate limits) |
| Gemma 4 26B-A4B letter logprobs (local), 12 seeds | Haiku via Claude plan | 12/12 (System 2 took most steps) |

## Results so far (BabyAI from BALROG, test seeds 0-49, 10 per sub-task)

| System 1 | System 2 | Success |
|---|---|---|
| none | Haiku (`claude-code/haiku`) | 46/50, mean reward 0.83, 5.7 s per call |
