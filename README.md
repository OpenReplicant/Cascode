# s1pair: a dual-process harness and System 1 skills

A fast **System 1** decision model answers each step of a task; a gate on its calibrated confidence hands the
steps it is unsure of to a **System 2** LLM. Skills are [system1-skills](../system1-skills) v0 skills: an Agent
Skill (`SKILL.md`) plus `system1.yaml`, with one policy per action and its risk. The harness adds what the standard
does not have yet (calibration, a gate per risk level, pins) under `x-s1pair`, and also reads its own older layout
(`system1/`).

- **Start here: `docs/tutorial.md`**, your first skill on your own environment, offline in a few seconds.
- Design: `s1-specs/` (start at `s1-specs/README.md`; the contracts are `contracts.md` and `modules.md`).
- Results: `results/`, and how to rerun each one: `REPRODUCE.md`.
- License: MIT (`LICENSE`). `tests/upstream_policy.py` is Apache-2.0, copied from SystemOneHarness's tests.

## Install and test

```sh
uv venv .venv -p 3.12 && uv pip install -p .venv -e ".[dev,claude,babyai]"
.venv/bin/pytest -q                 # offline: sockets blocked, no keys (about 3 min)
.venv/bin/pytest -q -m "not slow"   # the quick check (about 35 s)
```

Extras: `serve` (HTTP), `mcp` (MCP server), `claude` (Claude as System 2 through the Agent SDK), `babyai`,
`backends` (the span classifier).

## Use it

```sh
.venv/bin/s1pair run --arm s1_only   --seeds 0-99 --policy perfect  --out runs/perfect
.venv/bin/s1pair run --arm pair_step --seeds 0-99 --host-policy sealed/host-policy.yaml --out runs/pair
.venv/bin/s1pair serve --skill skills/order-desk     # POST /v1/s1/decide, /v1/s1/outcome
.venv/bin/s1pair mcp --skills <dir>                  # an agent grows and uses skills over MCP
.venv/bin/agentskills validate skills/order-desk     # the Agent Skills validator
```

Arms: `s1_only`, `s2_only`, `pair_step` (System 2 takes the refused step, System 1 resumes),
`pair_hint` (System 2 leaves a hint for the next System 1 steps).

### Add an environment, then a skill for it

No change to this repo; `docs/tutorial.md` walks through it with `examples/ticket-triage`. Write an `Environment` (`s1pair.core.env`: `reset`, `observe`, `execute`, `raw`, `close`)
and an `EnvKit` (`s1pair/experiment/envkit.py`: how to make an episode from a seed, its public view, its oracle,
its sealed action map), then declare it in your own package:

```toml
[project.entry-points."s1pair.environments"]
my-env = "my_package.s1:kit"      # a callable returning EnvKit(env_id="my-env", ...)
```

`s1pair envs` lists what is installed. A skill picks its environment by id in `system1/manifest.yaml`
(`environments`), and its triggers and eval cases name the same id. In a notebook or test,
`envkit.register("my-env", factory)` does the same for one process. Ids are unique; a clash is an error.

`s1pair new-skill NAME --env my-env` writes the skill: actions from your sealed map, triggers naming your
environment, eval cases from your oracle. Without `--env`, `--action NAME:RISK` writes a request skill for
`serve` or `mcp`.

### Calibration

```sh
.venv/bin/s1pair label runs/dev                 # oracle step labels -> runs/dev/evaluator/labels.jsonl
.venv/bin/s1pair calibrate runs/dev             # -> skills/order-desk/system1/calibration.json (bound_to the run's System 1)
.venv/bin/s1pair run ... --calibration auto     # default: use the skill's calibration.json only if bound to this run
.venv/bin/s1pair run ... --novelty-from runs/dev    # hand off states unlike the dev traces (reason novelty)
```

### Experiment: arms x thresholds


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
MODEL=<models>/pplx-decider-flash-v1.3-v4-noncausal-Q8_0.gguf scripts/serve-decider.sh &   # see scripts/serve-decider.sh
.venv/bin/s1pair run --arm pair_step --live --s1-wire systemone --s1-model http://127.0.0.1:8092 \
    --s2-model claude-code/haiku --host-policy sealed/host-policy.yaml --seeds 0-99 --out runs/pair-local
```

## Layout

The module (`s1-specs/modules.md` §10; `tests/test_core_boundary.py` keeps the core free of the edges):

| Path | What |
|---|---|
| `s1pair/core/` | actions and their compiler to questions, gate, encoder, decider wire, trace |
| `s1pair/skill/` | the skills standard: load, validate, manifest, contract tests |
| `s1pair/calibration/` | isotonic fit, ECE, the held-back bound, `calibration.json` bound to model and observer |
| `s1pair/loop/` | `PairController` (all four arms), host policy |
| `s1pair/sandbox/` | the untrusted observer in a child process |
| `s1pair/contracts/` | c0 models, hidden-key scan, JSON Schemas in `schemas/c0/` |
| `s1pair/s2/`, `s1pair/bindings/` | System 2 clients; System 1 wires |
| `s1pair/serve.py`, `s1pair/mcp_server.py` | the two ways in: HTTP and MCP |

Edges and test bed:

| Path | What |
|---|---|
| `s1pair/envs/` | order desk, BabyAI (as BALROG packages it), document labelling |
| `s1pair/evaluator/` | the sealed side: oracles, step labels, outcomes (the only code that sees reward or `goal_met`) |
| `s1pair/experiment/` | runner, arms grid, BALROG's own agent loop for reference |
| `skills/` | `order-desk`, `babyai`, `doclabel` |
| `examples/ticket-triage/` | the tutorial's environment, a package of its own |
| `plugin/` | the `system1-skills` Agent Skill, for an agent that grows skills |
| `sealed/` | host-owned: the sealed action map and host policy |
| `scripts/` | the local decision server, studies, `collect_results.py` |

## Results (order desk, test seeds 0-99)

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

## Results (BabyAI from BALROG, test seeds 0-49, 10 per sub-task)

| System 1 | System 2 | Success |
|---|---|---|
| none | Haiku (`claude-code/haiku`) | 46/50, mean reward 0.83, 5.7 s per call |
| Decider Flash v1.3 (local) | none | 6/50 |
| Decider Flash v1.3 (local) | Haiku, `pair_step` | 27/50 (29/50 with Haiku thinking) |
| Decider Flash v1.3 (local) | Haiku, `pair_hint` | 13/50 |

Every row has its run in `results/` and its command in `REPRODUCE.md`.
