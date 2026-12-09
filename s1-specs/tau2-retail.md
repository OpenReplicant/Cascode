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
| Skill | `skills/tau2-retail`: `SKILL.md` = τ²'s retail `policy.md` (read at build time from the pinned checkout, not copied, licence MIT noted), system1.yaml from `cascode new-skill` | the distillation pipeline's first case |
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
2. `cascode/envs/tau2_retail.py`: the evaluator's handle around `AgentGymEnv` (reward sealed), `PublicView`,
   candidate harvesting; extra `tau2`; registered as built-in `tau2-retail`.
3. The labeller from gold actions; its error rate checked by hand on 10 train episodes.
4. `skills/tau2-retail` via `new-skill`; then the System 1 layer proposed with `system1-convert` from `policy.md`.
5. Live: System 2 alone (NIM) on train for a baseline; Flash alone; the pair; calibrate on train; test once.

## Changes on 2026-12-07 (built; first live runs)

1. **Built:** the core change (`author: s2`, modules.md), `cascode/envs/tau2_retail.py`, `cascode/evaluator/tau2_labeler.py`,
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
8. **Run monitor** (`cascode/experiment/monitor.py`): the checks done by hand above (systematic termination reason,
   provider errors, invalid System 2 replies, repeated calls) run after each episode; alerts go to
   `<run>/monitor.jsonl`, and a live run stops early on a systematic failure (`--stop-early`).
9. **Rate limits.** The 74-task Flash train run lost 38 episodes to HTTP 429 from Substrate's gateway: System 2's
   NIM calls went through it because System 1 did (`CASCODE_S2_DIRECT=1` now sends System 2 direct). A rerun then
   lost episodes to NIM's own 40/min: the chat client now waits out 429s (Retry-After, else 15-60 s). The monitor
   stops a run when 30% of episodes fail on a provider. OpenRouter's free Gemma 4 26B was rate-limited upstream
   within 4 episodes. Bifrost (docs read 2026-12-07) rejects over-limit requests with 429; it documents per-provider
   `concurrency_and_buffer_size` (concurrency, queue depth) and `network_config.max_retries`, but not whether an
   upstream 429 is retried or a rate-limited request is held. Untested.
10. **kNN baseline over System 2's decisions** (`scripts/knn_baseline.py`, offline, leave-one-task-out; train only):
    432 System 2 steps from 39 tasks. Next-action agreement with System 2 57.6% (majority class `respond` 47.7%);
    writes 12% (7 of 57). Gated at vote share ≥ 0.8: 29% coverage at 69% agreement, and no writes. Word overlap
    copies the *kind* of step (reply, lookup) but not *which* write; the write needs the facts (status, items),
    which is what the belief-state test (plan §2d) and distillation by question target. Agreement with System 2
    is not correctness. Data: the Flash train run's partial traces (38 episodes cut by 429s). Results in
    `runs/knn-baseline-tau2`.
11. **Belief state (plan §2d), steps 2a-2b.** (a) Certain facts from tool results (`cascode/envs/tau2_belief.py`;
    observation field `belief` when `CASCODE_TAU2_BELIEF=1`): identity, orders with status/items/payment, payment
    methods, products, orders still to look up, calls already answered. (b) A belief from the customer's words:
    every write `requires` the customer's explicit confirmation (core `requires`, modules.md), asked of System 1
    when it chooses the write, by its calibrated probability of yes. Not yet: these answers persisted into the
    `belief` field across steps, other customer-word beliefs (which item is meant comes from the parameter
    questions already), and the information-gain chooser (step 3). Runs before this change had no confirmation check.
12. **Information-gain chooser (plan §2d step 3).** `BeliefState.gains()`: each lookup's gain is the number of unknown
    write preconditions it settles (tool results are certain); nothing before identity is verified; orders the
    customer named first; answered or failed calls gain nothing; product details stay with the deciders (whether
    they matter depends on intent, not a certain fact). The environment's `propose()` offers the best lookup and the
    controller's **rule tier** runs it without asking System 1, only for reads whose parameters are among the
    offered candidates (trace actor `rule`, note `rule: information gain ...`). On with `CASCODE_TAU2_BELIEF=1`.
13. **Precondition answers persist** (plan §2d): the controller passes each `requires` answer (P(yes)) to the
    environment's `remember()`; the τ² belief field shows them under `customer`, marked as about the latest customer
    message or an earlier one (a confirmation goes stale once the customer speaks again). Uncertain beliefs, unlike
    the tool-result facts beside them.
14. **Graph first (plan §2c "questions become queries"; skill-graph.md).** τ²'s six order writes also `require`
    `order_ok` (the order is in the status the write needs and belongs to the verified user), a policy rule over
    certain facts. The skill ships it as a registered SPARQL query in a graphboard map (`skills/tau2-retail/graph/`,
    pinned), with a `known` guard so a missing fact leaves the question to the decision model instead of answering
    no. `CASCODE_GRAPH_URL` wraps System 1 in `GraphFirst` (`cascode/bindings/graph_first.py`): the chosen action's
    preconditions go to graphboard (`POST <map>/v1/systemone`, state carrying this step's certain facts from the
    environment's `facts()`), the rest to the decider; graph answers carry `source: graph`. Checked against
    graphboard f32c90f: pending+owner yes, delivered no, identity missing left out; 8 ms after the first call.
15. **Question distillation, first result** (`scripts/question_distill.py`, OpenRouter `nvidia/nemotron-3.5-super-vl:free`;
    train traces only; `runs/question-distill-tau2`). 53 writes, 670 questions (12.6 per write): a rule over the
    transcript 35%, copying a value already there 30%, judgment about the customer's words 25%, a better view of the
    state 8%, a missing action 2%. The mix is similar for every write type. About two thirds are queries rather
    than model calls, which is what graph first (item 14) and the belief state target. The kinds are one provisional
    coding (plan §2c), tagged by a model, not checked by a person.
16. **Belief-state run** (`runs/t2-pair-flash-belief-train74`, Flash + NIM, the 74 train tasks, 2026-12-08): 32/74
    succeeded against 28/74 for the surprise rerun (`runs/t2-pair-flash-surprise-train74`; 5 of its episodes lost
    to a decider restart). The rule tier ran 279 steps (the chooser's lookups), System 1 556, System 2 513 (597 in
    the rerun); repeated or failed actions fell from 25 to 9, refusals from 82 to 22, surprise handoffs from 19 to 5.
    **But preconditions never ran:** the skill loader (`cascode/skill/standard.py`) copied only description, risk
    and params from `x-cascode.actions`, dropping `requires`; offline tests built the action space directly and
    missed it. So this run tested the belief state, the chooser and surprise, not the confirmation check or graph
    first (0 graph answers). Fixed, with a test through the real loader. NIM's prompt-cache hit rate was 0.6%
    (39k of 6.3M System 2 input tokens): NIM barely caches these prompts.
17. **Preconditions and graph first on** (`runs/t2-pair-flash-precond-train74`, Flash + NIM, the 74 train tasks,
    2026-12-08; same settings as item 16 plus the loader fix): **34/74 against 32/74**, all 74 completed, no
    monitor alerts. Per task: 7 gained, 5 lost (sign test p = 0.39): **no measurable change.** Preconditions now
    run: 132 graph answers (`order_ok`, 13 no) and 176 decider answers (`confirmed` 157, 67 no); 78 steps refused
    by a precondition, and every refusal handed the step to System 2 (528 System 2 steps against 513, System 1 566
    against 556, rule tier 278 against 279). Episodes with a precondition refusal succeeded 28/48, episodes asked
    but never refused 5/16, never asked 1/10 (outcome-correlated, not causal: harder tasks write more). The graph
    did its part (`order_ok` almost entirely from the graph); the decider's `confirmed` (did the customer say yes)
    says no 43% of the time, which is where the cost sits: calibrating that question, or a belief rule for an
    explicit yes, is the next target (`scripts/precond_report.py`). Two bugs surfaced on the first
    episodes, each fixed with a test: (a) graph answers carry `source: "graph"`, which c0 `NoulAnswer` forbade, so
    the runner's trace validation crashed the run (now an optional field; schemas regenerated); (b) System 2's
    prompt describes question keys as `<action>__<param>`, so it read `<action>__requires__confirmed` as a
    parameter `requires__confirmed` (s2_invalid). The prompt now says those keys are preconditions the harness
    checks, not parameters: **System 2's prompt differs from item 16's by that one sentence.**
18. **The `confirmed` "no" is right; item 17's next target was wrong** (offline, 2026-12-08, on item 17's traces).
    An explicit-yes rule (`cascode/envs/tau2_confirm.py`: the agent's last message asked for confirmation and the
    customer's reply is a short, unhedged yes; it only ever answers yes) was compared with the decider on all 157
    `confirmed` questions the graph left: rule yes and decider yes 28, rule silent and decider yes 85, rule silent and
    decider no 44, **rule yes and decider no 0.** The sampled "no" cases were correct: the agent had not asked yet
    (it was still looking things up when System 1 picked a write). So the cost is not a miscalibrated question but
    **System 1 choosing a write before the confirmation turn**; calibrating `confirmed` would not help. Next target
    instead: the write's place in the plan (an `ask_confirmation` respond step before any write, or the rule tier
    proposing it), measured on `next_action`, not on `confirmed`. The rule stays, off by default
    (`CASCODE_TAU2_CONFIRM_RULE=1`, with graph first on): it would have saved 28 of 113 decider "yes" calls and
    changes no decision, which the base-against-rule run can confirm when the GPU is free.
19. **Confirmation is an interface, chat by default** (the user, 2026-12-08: "confirmation could take on several
    forms and be optional"). `cascode/core/confirm.py`: when System 1 chooses an action and the confirmation
    precondition (`requires.confirmed`) is the only judgment below the threshold, the controller asks a Confirmer
    instead of refusing or handing to System 2. Default `ChatConfirmer`: a templated message run as the reply action
    (`respond`), naming the action and its parameters and asking yes or no; the customer's next message settles
    `confirmed` (the explicit-yes rule of item 18 when on, else the decider). Asked once per action and parameters;
    asked again, the step goes on as before. Per skill: `x-cascode.confirm: {via: chat | none, requires, reply,
    param}`; absent, chat applies where the space has `respond` and an action requiring `confirmed` (so
    `skills/tau2-retail` gets it with no change to its files). Other forms (host approval, a UI, a person) implement
    `ask(action, params, description)` and are passed as `confirmer=`. The trace shows System 1's refused write,
    then the confirmation step (actor `script`, binding `confirm`). **Untested live**: its effect on solved rate
    and System 2 calls is the next τ² comparison, against the measure of main taken before it (item 20, pending).
    Note: the confirmation text is the harness's template, not System 2's words, though `respond` is otherwise
    System 2's to write.
20. **Every τ² result so far was capped: τ²'s own judges had no key** (2026-12-08). τ² pins OpenAI models for its
    LLM judges: NL assertions (`gpt-5.4-mini`, in the reward of 29 of the 74 train tasks and 11 of the 40 test
    tasks) and communicate (`gpt-5.5`, not in retail's reward basis). There is no OpenAI key here, so on those tasks
    τ²'s scoring raised, τ² logged it and returned reward 0 with no record, whatever the agent did. **Items 16-17
    (32/74, 34/74) were out of at most 45 scorable tasks**, and the measure of main started today was stopped for
    it. Fix (the user: semantic, on the smartest NIM model available): `configure_judges()` in
    `envs/tau2_retail.py` points both judges at `CASCODE_TAU2_JUDGE` (default NIM `thinkingmachines/inkling-2-small`;
    K3, `moonshotai/kimi-k3.1-pro`, answered in 96 s and is too slow per task). The NL judge has no setting in τ², so
    its module constants are overridden at runtime; the Morphogen scorer does the same (a test keeps them equal).
    Checked live on task 1002: gold actions plus "There are 10 t-shirt options available." score 1.0 (DB 1.0, NL
    1.0). An episode τ² ends but cannot score now says so (`EVAL_FAILED` in the last result) and the monitor raises
    `eval_error`. Not comparable with published τ² numbers (different judge); comparable across our arms.
