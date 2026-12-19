# cascode: a dual-process harness and System 1 skills

> **Being rebuilt in place (2026-12-19).** The OpenReplicant re-plan (Substrate's [docs/replan-2026-12-18.md](https://github.com/OpenReplicant/Substrate/blob/main/docs/replan-2026-12-18.md), recorded as S-312 in its DECISIONS.md; where the build stands: [docs/replan-handoff.md](https://github.com/OpenReplicant/Substrate/blob/main/docs/replan-handoff.md)) makes Cascode the one core: a small Elixir cascading harness where System 2 is any LLM agent behind one wrapper and System 1 is the skills and fast-paths it grows. The Python line this README describes is kept at the tag `archive/python-1`.

## The Elixir loop (build steps 2 to 4)

Cascode is now the cascading agent loop, as an Elixir library (`lib/`, `test/`, `mix.exs`): it takes one input and
returns a decision. The input goes down the tiers (exact cache, rule match, nearest case, skills, System 2, abstain), each answering
with a confidence or abstaining, and every decision, every answer taught to the tiers and every outcome goes into an
append-only, hash-chained ledger. The loop is a value, not a process: whatever runs it holds and supervises it.

```sh
mix test          # offline, no dependencies; Elixir 1.18 / OTP 27
```

```elixir
{:ok, loop} = Cascode.new(ledger_path: "var/ledger.jsonl")
{decision, loop} = Cascode.decide(loop, %{"text" => "refund order 7"})
{:ok, loop} = Cascode.teach(loop, input, %{"action" => "refund", "confidence" => 0.9}, "system2")
```

`test/replay_test.exs` replays `test/fixtures/python_replay.jsonl`, recorded with this repository's Python
ExactCache and NearestCase by `scripts/replay/record_python_ledger.py`, and expects the same decision at every step.

**Skills** follow the [skill standard v0.1](s1-specs/skill-standard.md): an Agent Skill plus an optional `system1/`
folder with its triggers, a rule or tree fast-path and the hashes of both. The skills tier compiles them to match
clauses when the loop opens, and leaves out a skill whose files have changed since they were reviewed:

```elixir
{:ok, loop} = Cascode.new(ledger_path: "var/ledger.jsonl",
                          tiers: [{Cascode.Tier.ExactCache, []}, {Cascode.Tier.Skills, dirs: ["path/to/order-desk"]}])
```

`priv/skills/` holds System 2's starter skills (`brief`, `recall`, `note`, `plan-then-check`, `report`,
`propose-capability`). They are plain Agent Skills, written for System 2's tools.

**System 2** is the last tier: an LLM agent behind the [Agent Client Protocol](https://agentclientprotocol.com), asked
when every tier before it abstained. The backend is OpenCode (`opencode acp`, checked with 1.19.6); another is a module
with one function.

```elixir
system2 = {Cascode.Tier.System2,
           gateway: "http://127.0.0.1:8090/v1", api_key: key, private_key: local_key,
           recipes: "recipes.json", workspace: "path/to/files", skills: "priv/skills", actions: ["ship", "hold"]}

{:ok, loop} = Cascode.new(ledger_path: "var/ledger.jsonl", tiers: [{Cascode.Tier.ExactCache, []}, system2])
```

Each decision is one run, in an empty folder with a home of its own, so nothing carries over from the last. The backend
reaches the model and the tools only through Cascode, which counts every model call against the run's caps (steps,
tokens, time), keeps the gateway's key to itself, and writes each reply and tool call to the ledger. The tools are
`read`, `recall`, `note`, `delegate`, `ledger` and `file_gap`, as far as they are configured; any other tool is found
with `find_tools` and called with `use_tool`. The context manager keeps the start of each request unchanged, so the
model server's prompt cache is reused, and shortens old tool results to a pointer into the ledger. An answer is also
recorded as a `candidate`, from which no tier learns until `Cascode.teach/4` is called. The options are in
`Cascode.Tier.System2`; the decision's `by` says what it took (steps, tokens, cost and time, sub-agents included) or, when
it abstained, why; and the tests run it all against a scripted agent and a scripted model.

A **recipe** picks the model, the tools and the caps by the task's class (`"class"` in the input) and the operating
profile in force; the table is a JSON file (`Cascode.System2.Recipes`), and the ledger records the class, the profile,
the model, the cost and the time of each run. **Privacy** is above all of that: a task is private unless its input says
`"private" => false`, and a private task, with its sub-agents, only reaches models of the providers named as local. Each
request is checked as it leaves, and goes with a second key that the gateway holds to local models too. A task that is
not private gets no memory, workspace, tool or ledger entry that may hold private data.

The Python below stays as the reference for
replay checks.

A fast **System 1** decision model answers each step of a task; a gate on its calibrated confidence hands the
steps it is unsure of to a **System 2** LLM. Skills are system1-skills v0 skills: an Agent
Skill (`SKILL.md`) plus `system1.yaml`, with one policy per action and its risk. The harness adds what the standard
does not have yet (calibration, a gate per risk level, pins) under `x-cascode`; what it proposes back to the standard is
in `docs/integrations/standard-proposals.md`.

- **Start here: `docs/tutorial.md`**, your first skill on your own environment, offline in a few seconds.
- Design: `s1-specs/` (start at `s1-specs/README.md`; the contracts are `contracts.md` and `modules.md`).
- Results: `results/`, and how to rerun each one: `REPRODUCE.md`.
- License: MIT (`LICENSE`). `tests/upstream_policy.py` is Apache-2.0, copied from SystemOneHarness's tests.

## Install and test

```sh
uv venv .venv -p 3.12 && uv pip install -p .venv -e ".[dev,claude,babyai]"
.venv/bin/pytest -q                 # offline: sockets blocked, no keys (about 2 min)
.venv/bin/pytest -q -m "not slow"   # the quick check (about 20 s)
```

Extras: `serve` (HTTP, needed by `cascode serve`), `mcp` (needed by `cascode mcp`), `claude` (Claude as System 2
through the Agent SDK), `babyai`, `tau2` (tau2-bench, for `tau2-retail`), `retro` (stable-retro, any emulated game;
the ROM is your own), `backends` (the span classifier). Add `serve` or `mcp` to the install line above to use them.

## Use it

```sh
.venv/bin/cascode run --arm s1_only   --seeds 0-99 --policy perfect  --out runs/perfect
.venv/bin/cascode run --arm pair_step --seeds 0-99 --host-policy sealed/host-policy.yaml --out runs/pair
.venv/bin/cascode serve --skill skills/order-desk     # POST /v1/s1/decide, /v1/s1/outcome
.venv/bin/cascode mcp --skills <dir>                  # an agent grows and uses skills over MCP
.venv/bin/agentskills validate skills/order-desk     # the Agent Skills validator
.venv/bin/cascode pin skills/order-desk               # record a standard skill's file hashes, once you have reviewed them
.venv/bin/cascode schemas                             # write the c0 JSON Schemas to schemas/c0
```

Arms: `s1_only`, `s2_only`, `pair_step` (System 2 takes the refused step, System 1 resumes),
`pair_hint` (System 2 leaves a hint for the next System 1 steps).

### Add an environment, then a skill for it

No change to this repo; `docs/tutorial.md` walks through it with `examples/ticket-triage`. Write an `Environment` (`cascode.core.env`: `reset`, `observe`, `execute`, `raw`, `close`)
and an `EnvKit` (`cascode/experiment/envkit.py`: how to make an episode from a seed, its public view, its oracle,
its sealed action map), then declare it in your own package:

```toml
[project.entry-points."cascode.environments"]
my-env = "my_package.s1:kit"      # a callable returning EnvKit(env_id="my-env", ...)
```

`cascode envs` lists what is installed. A skill picks its environment by id in `system1.yaml`
(`x-cascode.environments`), and its triggers and eval cases name the same id. In a notebook or test,
`envkit.register("my-env", factory)` does the same for one process. Ids are unique; a clash is an error.

`cascode new-skill NAME --env my-env` writes the skill: actions from your sealed map, triggers naming your
environment, eval cases from your oracle. Without `--env`, `--action NAME:RISK` writes a request skill for
`serve` or `mcp`.

An environment in another process (a graphboard board, a world in a container) needs no Python here: serve
`observe` and `execute` over MCP or HTTP (`s1-specs/contracts.md` §1.4) and drive it with
`cascode.envs.remote`:

```python
from cascode.core import ActionSpace
from cascode.envs.remote import McpEnvironment
env = McpEnvironment.stdio("python", ["mcp_server.py", "BOARD", "--actor", "cascade"])   # or HttpEnvironment(url)
space = ActionSpace.from_dict({"actions": env.actions()})                              # the declarations it offers
```

### Calibration

```sh
.venv/bin/cascode label runs/dev                 # oracle step labels -> runs/dev/evaluator/labels.jsonl
.venv/bin/cascode calibrate runs/dev             # -> skills/order-desk/calibration.json (bound to the run's System 1)
.venv/bin/cascode run ... --calibration auto     # default: use the skill's calibration.json only if bound to this run
                                                 # and signed with CASCODE_CALIBRATION_KEY (calibrate signs when it is set)
.venv/bin/cascode run ... --novelty-from runs/dev    # hand off states unlike the dev traces (reason novelty)
```

### Experiment: arms x thresholds


```sh
.venv/bin/cascode experiment --seeds 0-19 --workers 4 --out runs/m4-offline     # noisy recorded S1, oracle S2
.venv/bin/cascode experiment --live --s1-wire systemone --s1-model http://127.0.0.1:8092 \
    --s2-model claude-code/haiku --seeds 0-99 --out runs/m4-live                # 4 arms x 8 thresholds
```

Writes `report.json`, `report.md` and `curve.csv`. Offline System 2 costs $0, so compare costs only on live runs.

Audits: `audit: {rate: 0.05, seed: 0}` in the host policy (pair arms; destructive audits block).
Fit calibrations on dev seeds (1000-1199), never on the test seeds they are evaluated on. Each record
names the score it calibrates (`confidence` or `probabilities[choice]`, whichever had the lower
held-out ECE).

## The cascade, profiles, and the MCP server

System 1 is a cascade of tiers in `cascode/core/` (`tiers.py`, `situation.py`, `compose.py`): `ExactCache` (a seen
situation), `NearestCase` (the closest stored case), `Abstain` (hand over to System 2), and the decision model
behind them. `SituationRouter` picks a path per situation and `Ledger` counts graded answers per situation and tier,
so a tier is switched on only once its measured error is low enough. A cascade is composed in a plain Python
profile (trusted host code, never a skill's or System 2's):

```sh
.venv/bin/cascode run --arm s1_only --seeds 0-99 --profile my_profile.py --out runs/profiled   # cascade(env) -> tiers
.venv/bin/cascode ledger --help                                                                # fit the ledger from labelled runs
```

The profile's description and `config_hash` go in the traces and bind a calibration to it: change the composition
and the hash changes, so an old calibration is not reused.

`cascode mcp --skills <dir> [--state <dir>] [--s1-model ...] [--s2-model ...] [--http HOST:PORT]` serves the harness
to an agent (needs the `mcp` extra). Over stdio by default; `--http` serves MCP's Streamable HTTP at `/mcp` instead (a
bare `PORT` binds 127.0.0.1; there is no authentication, so put a reverse proxy that owns it in front). The state
defaults to `<skills>/../.cascode`. Tools (`cascode/mcp_server.py`): `skills`, `skill`, `new_skill` (write a skill; its
instructions are stored once, in `x-cascode.instructions`; the reserved action names `finish`, `escalate`,
`next_action` and `goal_reached` are refused), `decide`, `recent_decisions`, `record_outcome` (a label for an
episode), `refit` (refit a skill's calibration from its labels). A failing tool returns its cause in one line, with
secret-looking values redacted. `skills` and `skill` also carry an MCP App view, `ui://cascode/skills`
(`cascode/views/skills.html`): the skills, and per skill its recent decisions and call rate.
`cascode hook` is the Claude Code prompt hook that lists the skills and their recent decisions.

## Plugin

`plugin/` is a Claude Code plugin: the `system1-skills` Agent Skill, for an agent that grows skills, and a
`UserPromptSubmit` hook. The hook runs `plugin/hooks/run-hook.sh`, which uses `$CASCODE_BIN` if set, else `cascode`
on `PATH`, else this checkout's `.venv`, and prints nothing if none is found. It reads `CASCODE_SKILLS` and
`CASCODE_STATE`, else the `cascode mcp` arguments in `.mcp.json` in the working directory (or in the file named by
`CASCODE_MCP_CONFIG`).

## Studies and Morphogen workloads (not results)

These scripts exist to be rerun; none of their output is a citable result yet (see `REPRODUCE.md` for what is).

| Script | What |
|---|---|
| `scripts/curve_pet.py` | an offline call-rate curve on PET: how the share of System 2 calls falls as cases are stored (`pet out`, `--seed`, `--target`, `--ledger-target`, `--min-n`). One seed and an ideal gold teacher so far: not citable |
| `scripts/model_sweep.py` | compare decision models only, on the same PET cases (`--label`, `--decider-url` or `--openrouter-id`) |
| `cascode/skillrun.py` | a Morphogen workload for any skill: System 1 alone decides every case in `$MORPHOGEN_INPUTS/cases.jsonl` with the skill in the working tree (`python -m cascode.skillrun SKILL_DIR`) |
| `scripts/morphogen/skill_score.py` | the judge's scorer for it: held, wrong and right per case against labels only the judge holds (`MORPHOGEN_PRIVATE`) |

## Live runs (never part of pytest)

| System 1 (`--s1-wire`, `--s1-model`) | Binding |
|---|---|
| `decisions`, an OpenRouter decision model, e.g. `perplexity/pplx-decider-v1.3:free` (needs `OPENROUTER_API_KEY`, `--env-file .env`) | B1 |
| `systemone`, a local decision server's base URL, e.g. `http://127.0.0.1:8092` (llama.cpp `/v1/systemone`) | B1 |
| `local`, llama-server URL serving any GGUF, letter logprobs | B7 |
| `chat`, a chat model prompted into the decision contract: an OpenRouter id, or `nim/<id>` on NVIDIA NIM (needs `NVIDIA_API_KEY`) | B6 |

| System 2 (`--s2-model`) | |
|---|---|
| `nim/<id>`, the default `nim/nvidia/nemotron-3.5-super-vl-120b-a12b` | NVIDIA NIM; needs `NVIDIA_API_KEY` (`--env-file .env`) |
| `claude-code/haiku` or `claude-code/sonnet` | Claude through the Agent SDK, billed to your Claude plan (personal use) |
| an OpenRouter chat model id, e.g. `nvidia/nemotron-3.5-super-vl:free` | needs `OPENROUTER_API_KEY` |

To meter every model call in a gateway (bifrost) instead of in the run, set `CASCODE_GATEWAY_URL` (or
`MORPHOGEN_GATEWAY`) and `CASCODE_GATEWAY_KEY`; through a gateway the `systemone` wire needs `CASCODE_DECIDER_MODEL`.
The other switches are in `cascode/gateway.py`. `CASCODE_GRAPH_URL` (a graphboard map's base URL) asks the graph
about preconditions before System 1.

```sh
# local Decider Flash on the GPU (the v4-noncausal GGUF is built by scripts/decider-v13-gguf/)
MODEL=<models>/pplx-decider-flash-v1.3-v4-noncausal-Q8_0.gguf scripts/serve-decider.sh &   # see scripts/serve-decider.sh
.venv/bin/cascode run --arm pair_step --live --s1-wire systemone --s1-model http://127.0.0.1:8092 \
    --s2-model claude-code/haiku --host-policy sealed/host-policy.yaml --seeds 0-99 --out runs/pair-local
```

## Layout

The module (`s1-specs/modules.md` §10; `tests/test_core_boundary.py` keeps the core free of the edges):

| Path | What |
|---|---|
| `cascode/core/` | actions and their compiler to questions, gate, encoder, decider wire, trace; the cascade (tiers, router, ledger, profiles) |
| `cascode/skill/` | the skills standard: load, validate, manifest, contract tests |
| `cascode/calibration/` | isotonic fit, ECE, the held-back bound, `calibration.json` bound to model and observer |
| `cascode/loop/` | `PairController` (all four arms), host policy |
| `cascode/sandbox/` | the untrusted observer in a child process |
| `cascode/contracts/` | c0 models, hidden-key scan, JSON Schemas in `schemas/c0/` |
| `cascode/s2/`, `cascode/bindings/` | System 2 clients; System 1 wires |
| `cascode/serve.py`, `cascode/mcp_server.py` | the two ways in: HTTP and MCP (`cascode/views/`: the MCP App skills view) |
| `cascode/models.py`, `cascode/gateway.py` | building System 1 and System 2 from a model name; routing calls through a gateway |
| `cascode/hook.py` | the Claude Code prompt hook (`cascode hook`) |
| `cascode/workflow.py` | stages, the outer loop's engine-free unit of work (`s1-specs/stages.md`) |

Edges and test bed:

| Path | What |
|---|---|
| `cascode/envs/` | order desk, BabyAI (as BALROG packages it), document labelling, tau2-bench retail, an emulated game (stable-retro) |
| `cascode/evaluator/` | the sealed side: oracles, step labels, outcomes (the only code that sees reward or `goal_met`) |
| `cascode/experiment/` | runner, arms grid, BALROG's own agent loop for reference |
| `skills/` | `order-desk`, `babyai`, `doclabel`, `factcheck` (keep or drop an extracted fact; graphboard's Cognee step), `tau2-retail` |
| `examples/ticket-triage/` | the tutorial's environment, a package of its own |
| `plugin/` | the `system1-skills` Agent Skill and the prompt hook, for an agent that grows skills |
| `sealed/` | host-owned: the sealed action maps (one per environment) and host policy |
| `scripts/` | the local decision server, studies, Morphogen scorers (`scripts/morphogen/`), `collect_results.py` |
| `docs/` | the tutorial, notes on the sibling projects (`docs/integrations/`: Morphogen, graphboard, Substrate, the standard) |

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
