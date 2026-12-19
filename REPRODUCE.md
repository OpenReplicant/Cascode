# Reproducing the results

> The code and commands below are the Python version's: check out the tag `archive/python-1` to run them.

Every reported number has a run in `results/` (its summary, small) and a command below. Traces stay in `runs/`
(gitignored). Runs from 2026-12-07 on record their commit, command and seeds in `summary.json` under `provenance`.
After a run: `.venv/bin/python scripts/collect_results.py <run>` copies its summary into `results/`.

## Setup

```sh
uv venv .venv -p 3.12 && uv pip install -p .venv -e ".[dev,claude,babyai,serve,mcp,backends]"
.venv/bin/pytest -q                 # offline, sockets blocked, about 2 min
.venv/bin/pytest -q -m "not slow"   # the quick check, about 20 s
```

What each tier needs:

| Tier | Needs |
|---|---|
| Offline | nothing: recorded System 1 policies, oracle System 2 |
| Local System 1 | a GPU, llama.cpp's `llama-server`, the Decider Flash v1.3 GGUF (`scripts/decider-v13-gguf/`); serve with `MODEL=<gguf> scripts/serve-decider.sh` (port 8092) |
| System 2 | `claude-code/haiku`: `CLAUDE_CODE_OAUTH_TOKEN` in `.env` (from `claude setup-token`); or a key for OpenRouter, NVIDIA NIM or Groq |
| Document labelling (PET) | the PET corpus files, which are not distributed here; point `CASCODE_DOCLABEL_CORPUS`, `_ONTOLOGY` and `_GOLD` at them |

Live commands below take `--env-file .env`.

## Offline (no keys, no GPU)

| Result | Command |
|---|---|
| The loop, all four arms, order desk seeds 0-99 | `cascode run --arm s1_only --seeds 0-99 --policy perfect --out runs/perfect` (and `--arm pair_step --host-policy sealed/host-policy.yaml`) |
| Calibration lowers ECE and binds to its run | `cascode label runs/dev && cascode calibrate runs/dev` |
| The M4 grid: 4 arms x 8 thresholds, noisy System 1 | `cascode experiment --seeds 0-19 --workers 4 --out runs/m4-offline` |

## Order desk (test seeds 0-99)

| Result | Run | Command |
|---|---|---|
| Local Flash v1.3 alone: 100/100, 0 confident errors | `s1-localflash13v4-100` | `cascode run --arm s1_only --live --s1-wire systemone --s1-model http://127.0.0.1:8092 --seeds 0-99 --out runs/s1-localflash13v4-100` |
| Hosted Decider v1.3 alone: 100/100 | `s1-decider-100` | `cascode run --arm s1_only --live --s1-model perplexity/pplx-decider-v1.3:free --seeds 0-99 --out runs/s1-decider-100` |
| Flash calibrated at ε 0.01 with Haiku: 50/50, 0.40 System 2 calls per episode | `m4-pilot-flash13-haiku` | `cascode experiment --live --s1-wire systemone --s1-model http://127.0.0.1:8092 --s2-model claude-code/haiku --host-policy sealed/host-policy.yaml --calibrate-from runs/dev-flash13-200 --grid 0.005,0.01,0.03 --seeds 0-49 --out runs/m4-pilot-flash13-haiku` |

## BabyAI from BALROG (test seeds 0-49, 10 per sub-task)

| Result | Run | Command |
|---|---|---|
| Haiku alone: 46/50 | `m9-babyai-haiku-test` | `cascode run --arm s2_only --live --skill skills/babyai --s2-model claude-code/haiku --seeds 0-49 --workers 2 --out runs/m9-babyai-haiku-test` |
| Local Flash alone: 6/50 | `m9-babyai-flash-test` | `cascode run --arm s1_only --live --skill skills/babyai --s1-wire systemone --s1-model http://127.0.0.1:8092 --seeds 0-49 --out runs/m9-babyai-flash-test` |
| Flash with Haiku, `pair_step`: 27/50 | `m9-babyai-pair_step-flash-haiku-nothink-test` | as above with `--arm pair_step --s2-model claude-code/haiku` |
| BALROG's own agent loop, Haiku | `m9-balrog-faithful-haiku` | `python scripts/m9/balrog_faithful.py --model haiku --seeds 0-49 --workers 2 --out runs/m9-balrog-faithful-haiku` |

## τ² retail (the 74 train tasks, seeds 1000-1073)

Flash (System 1, decider via the gateway) with NIM Nemotron (System 2). Environment for both rows:
`CASCODE_TAU2_BELIEF=1 CASCODE_S2_DIRECT=1 CASCODE_GATEWAY_URL=http://127.0.0.1:8090 CASCODE_GATEWAY_KEY=... CASCODE_DECIDER_MODEL=local/<gguf>`;
the second also `CASCODE_GRAPH_URL=http://127.0.0.1:8761/c/graph` (graphboard serving `skills/tau2-retail`,
`graphboard.py serve skills/tau2-retail --port 8761`). Design and reasoning: `s1-specs/tau2-retail.md` Changes 16-17.

| Result | Run | Command |
|---|---|---|
| Belief state, no preconditions: 32/74 | `t2-pair-flash-belief-train74` | `cascode run --arm pair_step --live --skill skills/tau2-retail --s1-wire systemone --s1-model http://unused --s2-model nim/nvidia/nemotron-3.5-super-vl-120b-a12b --env-file .env --seeds 1000-1073 --workers 2 --out runs/t2-pair-flash-belief-train74` (graph URL set, but preconditions were dropped by the loader then) |
| Preconditions and graph first: 34/74 | `t2-pair-flash-precond-train74` | as above, `--out runs/t2-pair-flash-precond-train74`; `python scripts/precond_report.py runs/t2-pair-flash-precond-train74` |

## Document labelling (PET)

| Result | Run | Command |
|---|---|---|
| Flash alone, test: 0.641 on the headline spans | `pet-test-headline-flash` | `cascode run --arm s1_only --live --skill skills/doclabel --s1-wire systemone --s1-model http://127.0.0.1:8092 --out runs/pet-test-headline-flash`, PET variables set; seeds and split in harness-spec M9 item 16 |
| System 2 writes questions | `s2-questions-pet` | `python scripts/s2_questions_eval.py --data <pet-spacy> --out runs/s2-questions-pet` |
| System 2 writes artifacts | `s2-artifacts-pet` | `python scripts/s2_artifacts_eval.py --data <pet-spacy> --out runs/s2-artifacts-pet` |
| Span classifier | `span-classifier-pet` | `python scripts/span_classifier_eval.py --data <pet-spacy> --out runs/span-classifier-pet` |

Seeds, splits and the reasoning behind each run are in `s1-specs/harness-spec.md`, in the Changes item that names
the run. Fit calibrations on dev seeds (1000-1199), never on the test seeds they are evaluated on.
