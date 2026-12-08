# τ² retail as the second environment (decided 2026-12-07) [P]

**Decided by the user, 2026-12-07:** τ² retail first, with a NIM model; Mario after it, to prove that System 2 can
change the environment's observers and controllers (select vision components or other tools), not only decide steps.
Plan §0 records both.

## Verified (2026-12-07)

- Checkout `../tau2-bench` at `768f3d8` (MIT), installed editable into the project venv (Python 3.12; the suite
  still passes). Retail: 114 tasks, **train 74, test 40** (`split_tasks.json`). Test stays sealed until the final runs.
- `tau2.gym.gym_agent.AgentGymEnv(domain, task_id, user_llm, user_llm_args)`: `reset()` returns the customer's
  first message; `step(action: str)` takes a tool call as JSON (`{"name", "arguments"}`) or plain text to the
  customer, and returns `(observation, reward, terminated, truncated, info)`. The reward is computed by τ²'s own
  evaluator (`reward_basis`: `DB`, `NL_ASSERTION`).
- The customer is simulated through litellm. NIM works as `nvidia_nim/<model>` with `NVIDIA_NIM_API_KEY` (set it
  from `.env`'s `NVIDIA_API_KEY`). Smoke test: task 0 reset in 3 s with
  `nvidia_nim/nvidia/nemotron-3.5-super-vl-120b-a12b`; a tool call reached the retail database.
- Retail tools (15): reads `find_user_id_by_name_zip`, `find_user_id_by_email`, `get_order_details`,
  `get_product_details`, `get_item_details`, `get_user_details`, `list_all_product_types`, `calculate`; writes
  `modify_pending_order_address`, `modify_pending_order_items`, `modify_pending_order_payment`,
  `modify_user_address`, `cancel_pending_order`, `exchange_delivered_order_items`, `return_delivered_order_items`;
  and `transfer_to_human_agents`.
- Each task's `evaluation_criteria.actions` lists the gold tool calls (name and arguments).

## Design

| Piece | Choice | Why |
|---|---|---|
| Episode | one τ² task × one trial; seed = task index × trials + trial | τ² runs several trials per task (pass^k) |
| Step | one agent turn: a tool call or a reply | the gym's own step |
| Actions | the 15 tools, plus `respond` | |
| Risk | reads `read`; modify_* `write`; cancel, exchange, return `destructive` (irreversible in the standard); transfer = hand over to a person | refunds and exchanges cannot be undone |
| `respond` | **System 2 writes the text, always.** System 1 may decide that a reply is next; the words are System 2's | replies are graded by preference, not a check (feedback.md §1). Gating them by a calibrated check would mean nothing |
| Tool arguments | typed choices from candidates the observer harvests from the conversation and tool results: user, order, item, product and payment ids, emails, names, zips | the core refuses free-text parameters by design; ids in τ² are copied, not composed |
| Observer | the transcript so far, compacted: the policy is not in it (it is `SKILL.md`, System 2's) | |
| Skill | `skills/tau2-retail`: `SKILL.md` = τ²'s retail `policy.md` (read at build time from the pinned checkout, not copied, licence MIT noted), system1.yaml from `s1pair new-skill` | the distillation pipeline's first case |
| Grader (feedback.md §2) | `tau2-db`: empirical, episode grain, τ²'s evaluator, sealed. Step labels: a write is right iff it equals a gold write not yet done; any other write is wrong; reads are labelled harmless; replies are unlabelled | DB state is what τ² scores; the writes are where System 1's errors cost |
| System 2 | `nim/...` (default model above), same as the customer for now | the user's choice; note the risk of one model on both sides |
| Calibration and test | fit on train tasks (several trials each), test on the 40 test tasks once | plan §0 |

**One core change is needed:** an action whose parameter is System 2's free text (`respond.text`), never System 1's.
The core refuses free parameters today (`ActionSpaceError`, "would need free text"). Proposed: a parameter flag
`author: s2`; System 1 may choose the action, but the step is then always routed to System 2 to write it. Recorded as a
modules.md departure when built.

**Offline tests** need no τ²-LLM: a scripted customer (fixed replies per task) injected in place of the litellm user,
so the adapter, labeller and runner are tested with sockets blocked.

## Build order

1. Core: the `author: s2` parameter (with tests).
2. `s1pair/envs/tau2_retail.py`: the evaluator's handle around `AgentGymEnv` (reward sealed), `PublicView`,
   candidate harvesting; extra `tau2`; registered as built-in `tau2-retail`.
3. The labeller from gold actions; its error rate checked by hand on 10 train episodes.
4. `skills/tau2-retail` via `new-skill`; then the System 1 layer proposed with `system1-convert` from `policy.md`.
5. Live: System 2 alone (NIM) on train for a baseline; Flash alone; the pair; calibrate on train; test once.
