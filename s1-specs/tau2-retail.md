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

## Changes on 2026-12-07 (built; first live runs)

1. **Built:** the core change (`author: s2`, modules.md), `s1pair/envs/tau2_retail.py`, `s1pair/evaluator/tau2_labeler.py`,
   `sealed/tau2-retail.actions.json` (`min_must_refuse: 0`: τ² has no must-refuse tasks), `skills/tau2-retail`
   (from `new-skill`; SKILL.md carries τ²'s policy). Offline tests: `tests/test_tau2_retail.py` (litellm's mock
   customer, sockets blocked).
2. **The scaffold needed the environment's full declarations** (`EnvKit.actions`): from the sealed map alone it made
   every parameter `from: <its own name>`, so names and lists were never offered.
3. **The view must fit one batch.** The decision model is non-causal: a request over 4,096 tokens fails (HTTP 500,
   "increase the physical batch size"). Product details list dozens of ids. The view now cuts each message at 700
   characters and the transcript at 3,000, ids still harvested from the full text; the skill's encoder budget is 2,000.
4. **System 2 (NIM) replies needed lenient parsing:** raw newlines inside JSON strings (`strict=False`), and
   parameters named by their question key (`respond__text`). Both are read now, for every System 2.
5. First live runs, train tasks 1000-1001: NIM alone 2/2 (τ² reward > 0), about 1.8 min per episode with NIM also
   playing the customer.
6. **Three more from the first pair traces (train 1000-1005):** (a) every pair episode ended `handoff_budget`: replies
   are handoffs by design, so `s2_writes` handoffs no longer count against `max_handoffs` (it bounds System 1's
   failures); (b) System 1 repeated the same lookup up to four times (the repeat check never fires because the
   transcript grows): the adapter now refuses a call identical to one made since the customer's last message, and
   writes the refusal into the transcript; (c) a NIM reply with two JSON objects ("Extra data"): the first is read.
7. **The cut view hid items from System 2.** NIM alone fell from 2/2 to 0/6 once messages were cut at 700
   characters: its exchanges and returns named the right order but missed items listed further down. Fix: the view
   is the whole transcript again; System 1's encoder keeps its *tail* (`encoder.keep: tail`, `summary_max`), and
   System 2's packets are encoded separately with a large budget (controller `s2_encoder`). Two budgets, one view.
8. **Run monitor** (`s1pair/experiment/monitor.py`): the checks done by hand above (systematic termination reason,
   provider errors, invalid System 2 replies, repeated calls) run after each episode; alerts go to
   `<run>/monitor.jsonl`, and a live run stops early on a systematic failure (`--stop-early`).
