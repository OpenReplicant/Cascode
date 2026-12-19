# The big picture: composable environments, a dual-process core, and a manager loop [P]

Status: proposal, written 2026-12-03 after M9 step 1. Nothing in M0-M9 depends on it. The user wants
to build this next, alongside an environment with realtime speech in and out. Tags as in the other
specs: [P] proposal, [U] unverified, [R] research.

## 1. One idea: everything is an environment

The upstream contract is small: an environment can be observed (`observe() -> Observation` with
text, fields, candidates, terminal, realtime) and acted on (`execute(action, params) -> Result`).
The harness already treats the order desk and BabyAI this way. The proposal is to apply the same
contract at every level:

- A **world** (a game, a warehouse, a running software system, a conversation) is an environment.
- A **port** that connects to a world (a gym wrapper, an MCP server, a browser, a microphone and a
  speaker) is an environment too: it observes raw events and executes payloads.
- **The agent itself is an environment for the level above it.** Observing an agent means reading its
  traces, handoffs, confidence and outcomes. Acting on it means changing its skill, observer,
  thresholds or knowledge. This is the user's framing ("the agent is an environment interfacing with
  external environments"), and it is what lets one loop manage another.

With one contract, modules can be moved around: a small test environment isolates one capability,
and larger environments are built by wiring the same modules together.

## 2. The modules

| Module | Contract | What it is | Exists today |
|---|---|---|---|
| **Port** | raw events in, payloads out | a connection to a world: sensors and actuators | `BabyAIEnv`, `SeededOrderDesk` (built in); upstream MCP and browser environments |
| **Observer** | `observe(raw, goal, prev) -> Observation` | perception: raw events into fields and candidates; pure, sandboxed | `skills/*/system1/observer.py` |
| **Actuator** | `(action, params) -> payload` | turns a chosen action into what the port accepts | spec only (contract test 4) |
| **Skill** | SKILL.md + `system1/` assets + manifest | procedural memory: how to act in a kind of world, portable between hosts | `skills/order-desk`, `skills/babyai` |
| **System 1** | `decide(state, questions) -> probabilities` | a fast decision model choosing among offered options | Decider Flash v1.3 local, letter-logprob GGUFs |
| **Gate** | probabilities + risk level -> run / refuse / hand off | trust: calibrated thresholds per risk level, error bounds | `cascode/calibration/`, host policy |
| **System 2** | `respond(packet, skill_md) -> step / hint / stop` | slow deliberation on handoffs, hints and audits | Haiku through the Agent SDK, OpenRouter models |
| **Evaluator** | sealed: outcomes and labels the agent never reads | the grader | `cascode/evaluator/` |
| **Knowledge** | query / assert / retract, with provenance | what the agent knows about this world | missing (the user's graph agent) |
| **Manager** | a loop over the agent as an environment | monitor, analyze, plan and execute changes to the agent | designed upstream as the **dual loop** (SystemOneHarness `docs/dual-loop.md`; run once end to end on Super Mario, 1 of 3 passes to 2 of 3 with one instruction change); its platform half lives in HarnessRouter, not in the library we pin; not wired here |

## 3. How it fits together: two loops

```
                 ┌──────────── Manager (MAPE-K over the agent) ─────────────┐
                 │  Monitor: traces, handoffs, refusals, outcomes (dev only) │
                 │  Analyze: failure clusters, novelty, stale assets         │
                 │  Plan:    System 2 or a coding agent drafts a change      │
                 │  Execute: contract tests -> shadow runs -> promote        │
                 └───────────────▲───────────────────────────┬──────────────┘
                                 │ observe the agent         │ change skill / observer /
                                 │                           │ thresholds / knowledge
  ┌──────────────────────────────┴───────────────────────────▼──────────────────────┐
  │ Agent                                                                           │
  │  Port ─raw─► Observer ─state─► System 1 ─p─► Gate ─run─► Actuator ─► Port       │
  │                 ▲                             │ refuse / hand off               │
  │                 │ query                       ▼                                 │
  │             Knowledge ◄──assert (gated)── System 2                              │
  └─────────────────────────────────────────────────────────────────────────────────┘
                                 ▲
         Evaluator (sealed): reads the world and the traces, writes outcomes and labels.
         Neither loop can read or change it.
```

**The inner loop** is what the harness is today: perceive, decide fast, gate on calibrated
confidence and risk, hand hard steps to System 2.

**The outer loop is a MAPE-K manager** (Monitor, Analyze, Plan, Execute over Knowledge), the
architecture of autonomic computing. Its managed system is the inner agent: its skill, observer,
actuator, thresholds and knowledge. The specs already contain its parts without the loop: distill
(harness-spec §8.1) is Plan, contract tests (§8.2) and shadow runs are the safety check on Execute,
and the ladder is promotion. What turns them into a loop is a trigger. An `observer_error`, a cluster
of handoffs with the same reason, or failing dev episodes starts a repair job, rather than only
handing a single step to System 2.

**The same manager can manage an external software system.** That is the user's planned MAPE-K agent
over a mapped software system. With the graph agent as its Knowledge, the software system is just
another port. The harness supplies what such managers usually lack: trust in Execute (calibrated,
risk-gated actions, deferral to a slower decider, audits) and a grader the agent cannot touch (the
system's tests and service-level checks, sealed).

**The one fixed rule across both loops:** whatever grades the agent stays outside its reach. The
agent may write its own observer, skill and knowledge; it may never write or read its evaluator, its
labels or its held-out seeds. Off-the-shelf benchmarks matter for this reason: they bring their own
grader.

### Two different "duals"

**Dual loop** (upstream) is about *improvement over time*: an outer reasoning harness tunes an inner
harness's configuration (what the model is told and shown, what it may do, its pace), one change per
version, validated with the inner model's own runs, recorded in a ledger. **Dual process** (this
repo) is about *each step*: a fast decision model acts when its calibrated confidence clears the gate
for that risk level, and hands the step to a slower model otherwise. Upstream has only a stub of the
second (a refused step ends the run `incomplete` with a `handoff` record). The two are orthogonal and
compose: the manager in the diagram above *is* the dual loop, and its inner harness is the dual-process
agent. Upstream's three boundaries match ours: the world's truth is not configuration; nothing in
configuration chooses for the model; every version is reversible and attributed.

## 4. Memory, by kind

"There are many ways to do memory." Each kind has a home in the module table. The design questions
are the same for all of them: who writes, when it is read, how a write is checked, and how it goes stale.

| Kind | Home | Writer | Read when | Status |
|---|---|---|---|---|
| Working | encoder history (last N steps) | the loop | every decision | exists |
| Episodic | traces (files) | the loop | never, so far | written, not read back |
| Semantic | Knowledge graph | System 2 / manager, gated | observer queries; System 2 packets | missing |
| Procedural | skills | manager (distill), gated by contract tests | every episode | exists, hand-written |
| Meta (knowing what it knows) | calibration records, bound to the model | manager, from labelled dev runs | every gate decision | exists |

Rules carried over from the skill design: System 1 never writes memory. A write is an action with a
risk level (assert a fact = write; change the ontology = destructive). Every fact records its source
and when it was checked (the "catalogs" idea in research-world-modeler.md), so stale facts get low
confidence and trigger a re-check rather than an answer. Consolidation (traces into facts, facts
into skill patches) is distillation on a slower timescale.

First test [P]: BabyAI's spatial memory. The agent sees a 7x7 window, and "open the yellow door"
needs it to remember where the key was. A small graph (objects, positions updated from its own
moves, "key opens door") is measurable as success with and without it on the same seeds. The graph
can also predict the next observation, scored by a sealed evaluator (research-world-modeler.md, hard
problem 2).

## 5. Realtime speech in and out [P]

Speech is a port, not a separate system. Upstream already has the flag: `Observation.realtime`, "the
world moves whether or not a decision is made". The controller treats a refused decision as a tick,
not a stop, and keeps history short.

- **Sensors:** streaming speech recognition gives events: partial transcript, end of utterance,
  the user starting to speak while the agent talks (barge-in), silence length.
- **Actions:** `speak(text)`, `stop_speaking`, `backchannel` ("mm-hm"), `wait`, plus the task's own
  actions. Speaking to a person is outward-facing, so `speak` gets a risk level above read.
- **The division of labour fits dual-process well.** System 1 does turn-taking: whether to speak now,
  wait, back off when interrupted, or backchannel. These are small choices among offered options,
  made often. System 2 writes what to say. This is **propose-then-select** (harness-spec "Note on
  scope (2026-12-03)"): System 2 or a generator drafts k utterances, and System 1 chooses and gates.
  Free text never comes from System 1.
- **Latency is the hard constraint.** Turn-taking needs responses well under a second. Local Flash
  v1.3 takes about 1.4-1.5 s per decision on the GTX 1070, so it is too slow as is. Options: a smaller
  or distilled System 1 for turn-taking only, decisions on partial transcripts before the utterance
  ends, or precomputed choices that wait for a trigger. [U: measure before choosing.]
- **Grader:** a scripted simulated user with sealed expectations (when a reply is due, when an
  interruption must stop speech, what the task outcome should be). Speech recognition and speech
  synthesis can be replaced by text in tests, so the decision part is testable offline and the
  audio part separately.

## 6. Small environments, then composition [P]

Each small environment isolates one capability, with its own grader:

| Environment | Tests | Grader | Status |
|---|---|---|---|
| Order desk | refusals, irreversible actions, risk gating | goal check + must-refuse rule | done (saturated for Flash v1.3) |
| BabyAI (BALROG) | partial observability, spatial memory, long horizons | reward > 0, BFS oracle labels | M9, in progress |
| TextWorld (BALROG) | carrying a distilled skill to a new world | game score | next rung |
| Turn-taking toy | realtime decisions, interruption, timing | simulated user with sealed expectations | proposed |
| Browser task | open action spaces, propose-then-select | task success | later rung |
| Mapped software system | MAPE-K, graph knowledge, safe Execute | tests and service-level checks | the user's target |

Then compose: **the order desk by voice** = the order-desk world + the speech port + both skills.
It tests whether modules move without rewrites: the same order-desk skill should work when its goal
arrives as speech instead of text, and the turn-taking skill should work whatever the task behind it.

For this, a skill must bind to **port capabilities**, not to one environment id. Today the manifest
says `environments: [{id: babyai}]`. A composable manifest would say what it needs ("text
descriptions of a grid view"; "speech events in, speak out"; "an order-state record"). A host would
then wire any port that provides those capabilities.

## 7. What M9 says so far about the System 1 skills standard

Porting the standard to a second environment (BabyAI) was the first real test of the skill format.

**Held up without changes:** SKILL.md plus `system1/` assets with manifest hashes and staleness;
the sandboxed, pure observer; the sealed action map; risk levels; contract tests as a gate before
any episode. The BabyAI skill uses the same format, passes `agentskills validate`, and ran end to end
offline on the first try.

**Order-desk assumptions were baked in**, and each surfaced on day one:
1. Contract test 3 required the observer text to contain "Shipped:" and "Cancelled:".
2. Contract test 6 required at least 4 must-refuse cases. Every BabyAI mission is solvable.
3. The controller ends an episode when the same action repeats on the same observation. That's right
   for a workflow, wrong for a game, where it's a wasted step and the environment's own budget ends
   the episode.
4. In the System-2-only arm every step counts as a handoff, and the handoff budget (10) silently capped
   episodes at 10 steps.
5. The System 2 prompt assumed every action has parameters. Haiku put `next_action` into the params
   of parameterless moves and 3 of 4 smoke episodes ended invalid.
6. System 2 can declare "finish". In a workflow that is a real decision; in a game the environment
   decides when the episode is over. [Correction 2026-12-06: this one was not made per-environment, for either system, until
   harness-spec M9 step 3 item 7 (`EnvKit.agent_stops`).]

These are now per-environment settings (`cascode/experiment/envkit.py`, and the sealed map's `evals`).
The lesson for the standard: **a skill needs a host-side environment profile** that declares the
episode shape: workflow, game or realtime; whether refusal is ever correct; what ends an episode; and
which predicates the observer must state.

**Gaps the bigger picture exposes:**
- **The reflex's instructions reach System 2.** `config.yaml: instructions` goes into the encoded
  state, which System 2's packet carries. So "short text for the reflex" and "full text for System 2"
  are not separated. Found while keeping the BabyAI prompt equal to BALROG's.
- **No memory slot.** The observer gets `prev` (one step back). The standard has no place to declare a
  dependency on knowledge or persistent memory, and nothing to bind it to (as calibration is bound to
  a model).
- **No timing budget per decision.** Realtime skills need one (turn-taking under a second); the
  standard only limits the observer's call time.
- **Binding to environment ids, not capabilities** (section 6).
- **Authorship.** The manifest already allows `author: llm | gepa`, and every asset records which
  SKILL.md it was derived from. So the standard anticipates machine-written skills, but nothing in the
  harness writes one yet. Distill is the standard's real test: if System 2 can produce a skill that
  passes the gate for a world it has not seen, the format is doing its job.

## 8. A build order [P]

1. Finish the M9 measurements on BabyAI (Haiku alone, then the pairs) with the hand-written skill, as
   the baseline everything else is compared to.
2. **Module contracts (c1):** port, observer, actuator and environment profile as written contracts,
   with the order desk and BabyAI as the two reference implementations.
3. **Turn-taking toy environment** with text standing in for audio, then the audio port.
4. **Distill as the first manager job:** System 2 writes `skills/babyai` from scratch; compare it with
   the hand-written one.
5. **Knowledge module:** the graph agent as BabyAI's spatial memory, measured with and without.
6. **Compose:** the order desk by voice.
7. TextWorld, to check that 4 and 5 carry over unchanged. Then the mapped software system.

Scope note: items 2-6 touch things CLAUDE.md lists as frozen ("the ladder", "GEPA") only in their
smallest form (one repair loop, dev seeds only, no GEPA library). The user decides when to unfreeze them.

## 9. Superseded by plan.md (2026-12-06)

A first draft of this section (System 1 as a cascade shipped in the skill, the build graph, who writes
the edge) was written on 2026-12-06 and replaced the same day by `s1-specs/plan.md`, after reading the
neighbouring projects: the system1-skills standard already defines the skill folder (observers, policies,
cases), MetaSoar already has the cascade by cost and the evidence on decision backends, and Morphogen is the
judge (the builder is ordinary Claude Code). The plan places this harness among them. Git keeps the draft.

## 10. Self-expansion: two routes, and who manages (the user, 2026-12-07) [P]

**Corrected 2026-12-17 (Substrate S-308).** Who manages has moved since this section was written. Substrate's agent is a
belief, desire, intention (BDI) agent on this loop: an intention that no action, skill or observer serves becomes an
intent for a worker of the user's choice, so System 2 never writes code itself. A worker's change takes effect in the
running instance at once, **marked provisional**, and Cascode undoes it if Morphogen's judge refuses it; how long a
provisional change may run without a verdict is open (the owner's to decide). Morphogen's keeper is a second agent on this
loop (observers over the system, System 1 for routine, System 2 for novelty) that deploys only what the CI judge signed.
**Log mining** (patterns in the logs turned into procedures) is System 1 learning, which both reuse. Environments as
declared below stand; the map, catalogs and blueprints they sit in become files in Morphogen's `morphogen-spec`, with
Backstage one import and export (rule 4 below).

**The split (refined by the user, 2026-12-07).** **Substrate is MAPE-K over any software-controlled system**, a
collection of agents being one case. What it manages are **environments**. Environments **nest**:
- **An agent is an actor in one or more environments.** It is bound into each through its skills for that
  environment, each with its own observer. That is how one agent adapts to several environments: its skills are its
  map of regimes (plan §2c), and calibration is already bound per observer, so it never carries over between them
  unread.
- **An agent is itself an environment to the level above.** Its skills, observer, thresholds and components are what
  the manager observes and changes (§3).
- **The manager is an actor in the top environment,** and the person is the actor above it.

**What an environment declares: its ports, nothing else (revised 2026-12-07).** The first version had each
environment list its actors, observers, actuators and grader. Four of those are in the wrong place:
1. **Actors are not listed by the environment.** One agent acts in many environments, so every environment file
   would change when an agent joins. The binding already runs the other way: a skill's manifest names the
   environments it is for. Actors declare where they act; the manager discovers who is in an environment at run
   time, as part of monitoring. (Today the service reads only the first environment a manifest names; an actor in
   several reads the whole list and picks skills by the environment a request comes from.)
2. **Observers belong to the actor.** The environment offers raw observations (`env.raw()`, a page, a camera frame).
   Each skill's observer turns that into its own state; two actors can read the same environment differently, and
   calibration is bound to that observer.
3. **The grader is named, not configured.** Settings in a file actors or the manager can edit would not be sealed.
   As in Morphogen, the declaration points at a grader cell; its trusted settings stay in the operator's
   `morphogen.local.yaml`.
4. **No new format.** OpenEnv and Gymnasium already declare the interface and spaces; Substrate and Morphogen already
   describe things as Backstage entities in `catalog-info.yaml`, with Morphogen cells on them. An environment is a
   Backstage System entity holding its ports and a reference to its grader cell; nesting is Backstage's `partOf`.

So an environment declares its **ports**: the raw observation shape; its actions, each with a risk level; what
counts as an episode or case; a reference to its grader; its parent. An agent is an environment because it exposes
ports too: traces, health and outcomes going out; refit, `new_skill` and component swaps coming in, swaps at high
risk; its grader a Morphogen cell. The test of the shape: BabyAI, doclabel and "an agent seen by its manager" all
fit it without special cases. The format itself waits until the second environment (BabyAI) runs, so it comes from
two real cases.

**Deployment (the user, 2026-12-07).** Substrate deploys from one config or compose file that pulls the repos and
dependencies it needs, each pinned. That file is where a component swap lands: a swap is a change of one pin, and
rollback is the previous pin (the table below). The environment declarations above say what each part exposes; the
compose file says which version of each part is running.

The harness is one actor's inner loop. Self-expansion requests (a new skill, a better observer, a different
decider) leave the actor and go to the manager of the environment that contains it. An actor asks for help, but it
never rebuilds itself.

**Two routes, handled differently:**

| | Learned policy | Component swap |
|---|---|---|
| What changes | calibration curves, artifact trust, question and option sets, situation thresholds | the decider model or backend, an observer or vision pipeline, a harness component, the System 2 model, an executor |
| How often | continuously, per outcome | rarely, per proposal |
| Who decides | the agent itself, inside its declared bounds (A6, B4) | the manager proposes, Morphogen judges, a person approves high-risk swaps |
| Evidence | posteriors on outcomes, held back by group | a per-case verdict on cases the author never saw, plus a shadow run |
| Undo | trust decays; a bad artifact loses on P(right) | an explicit rollback to the pinned previous component |
| Blast radius | one decision kind in one skill | everything downstream of the component |

A component swap also resets every policy bound to it: calibration is bound to model and observer hashes, so a new
decider starts at gate NEVER until it has been recalibrated. That reset is part of the cost of the swap, and the
judge must count it.

**System 2's roles, beyond answering a held step** (Morphogen's three roles: improver, adversary, judge):
1. **Tier:** answers a step held below the gate (B1).
2. **Generator:** writes artifacts for tasks, each with its executor (B3a). Feeds learned policy, or proposes a swap.
3. **Adversary:** writes fresh held-out cases, intent tests and attempted cheats against a proposed change.
   A different model or user from the generator.
4. **Never the judge.** Morphogen's judge is deterministic and runs under its own user.

**Who runs the manager.** Recommended: **a Claude Code agent, not another instance of the harness.** Its decisions
are rare, varied and high-impact: which agent needs what, policy or swap, which executor, when to ask a person.
That is System 2 work with no recurring volume to compile. Where its own decisions do recur (triaging incoming
requests: route to policy or swap, pick an executor), it uses the harness **as a tool** (`cascode mcp`), like any
other agent. That is one level of recursion, not a tower: the manager can make some decisions fast, but it does not
run itself inside the harness. Above the manager there is only the person. The judge stays outside both.

**Corrected 2026-12-08 (the user): the manager is Morphogen, not a new agent.** Morphogen was planned as the full
MAPE-K system: its Improver monitors (observers, the meter), analyses, plans and executes through agents and
optimizers; its Judge is deterministic and segregated; its Adversary writes what candidates must survive. Built so
far (checked 2026-12-08): the Judge and the optimizers; the improve loop (Morphogen PLAN 8g) and the Adversary
(8h-8j) are open, and live monitoring is not yet in its plan: proposed in
`docs/integrations/morphogen-live-monitor.md`, decoupled by files only (catalog, evidence, events). A
cell is a MAPE-K-managed component, so "the manager" above is Morphogen's Improver over this agent's cells, and
§11's Analyze/Plan/Execute are its. Substrate is the package that shows how to wire it all as one stack (Morphogen,
graphboard as knowledge, several agents, gates). For this harness that means: `monitor.jsonl` becomes an Improver
observer; the τ² skill and the harness code become cells (§11's two kinds of edit, two cells); judging cost and
held-out budgets decide the seed sets. The paragraphs above are kept as written.

Open: whether the manager is Substrate's own process or a Claude Code session started by `scripts/start.sh` (today
it is the latter: graphboard's agent, formerly mapkit, now checked out at `../graphboard`).

**Corrected 2026-12-12 (the user, Substrate S-239): two levels, and the upper one is a manager in Substrate.**
Morphogen stays MAPE-K over one cell (Improver, Adversary, Judge). Above it, a manager agent that lives in Substrate
is the front door: the agent the person talks to, with the whole stack as its environment, separate from Morphogen's
improve-and-judge role. graphboard becomes skills and tools the manager loads, with no separate graphboard agent.
It runs on the smartest model available through the gateway and delegates down; where its routing recurs it can use
this harness as a tool, as recommended above. Not built yet: `start.sh` still launches graphboard's agent. Research:
Substrate `docs/research/manager-agent-prior-art.md` and `docs/research/workers.md`.

**Corrected 2026-12-12 again (the user, Substrate S-242): every agent runs the same loop, and Morphogen is the
judge.** MAPE-K is the shape of any agent's loop, not a component: an agent on a task, a skill deciding and the
manager over the stack each monitor, analyse, plan and execute over knowledge kept outside the context window
(graphboard); a level differs only in what it manages, and a loop that manages its own parts needs the judge.
Morphogen is the judge (verdicts on held-out cases, no model, not editable by proposers) plus practice scoring
(`measure`, `probe`); it proposes nothing and starts no work on its own, so it has no Improver acting by itself.
Proposers are the person, the agent, a specialist the agent delegates to, or an optimizer (an algorithm searching a
cell's bounded space on practice scores, shipped as a module on the proposer's side); whichever proposes, only a
verdict lets a change in, and what better means is a person's. `event.v1` is one format every level writes and
reads, not an input for Morphogen alone. For this harness: it generates as a proposer (never "for the Improver"),
and `monitor.jsonl` becomes `event.v1` lines any level's agent may read.

## 11. Improving the harness while it runs: the monitor, and two kinds of edit (the user, 2026-12-07) [P]

**What happened (τ² retail, first live runs, 2026-12-07).** Each fix below was found by reading traces mid-run and
matching a failure signature, by hand. That is the Monitor and Analyze of MAPE-K done manually:

| Seen in the traces | Diagnosis | Fix | Kind of edit |
|---|---|---|---|
| decider HTTP 500, "increase the physical batch size" | the non-causal model takes one 4,096-token batch; product details overflowed it | encode the view for System 1 within a budget | skill (config) |
| NIM alone fell from 2/2 to 0/6; right orders, missing items | the budget fix also cut what System 2 sees | one view, two budgets: System 1 keeps the tail, System 2 gets it whole | harness (code) and skill (config) |
| every pair episode ended `handoff_budget` | replies are handoffs by design and were counted as failures | `s2_writes` handoffs leave the budget | harness (code) |
| the same lookup run four times | the repeat check never fires on a growing transcript | the adapter refuses a call repeated since the customer's last message | harness (environment adapter) |
| `s2_invalid`: raw newlines, `respond__text`, two JSON objects | System 2's replies vary in form | lenient parsing of System 2's reply | harness (code) |
| the scaffold offered names as candidate lists | it read parameter names, not declarations | `EnvKit.actions` | harness (code) |

**The two kinds of edit** (the line Substrate must draw):

| | Harness edit | Skill edit |
|---|---|---|
| What changes | code: controller, parsing, adapters, budgets in code, the monitor | the skill's files: config (encoder, gate), observer, instructions, actions |
| What it invalidates | nothing bound to a skill; recorded runs stay comparable only if behaviour is unchanged | the skill's pins and **its calibration** (bound to config, observer and SKILL.md hashes): the certificate must be refitted |
| How it is judged | rerun the same seeds, old version against new, by Morphogen; no refit | rerun, *and* recalibrate on dev, *and* test on held-out; costs live runs |
| How fast | minutes | hours (live dev runs) |
| Who may make it | a coding agent, judged; a person for anything touching sealing or the grader | a generator (System 2, a coding agent), judged; a person for risk levels, ε or the grader (feedback.md §3a) |

An edit that touches both (the view, above) counts as a skill edit: the slower, stricter path.

**What was built: the Monitor** (`cascode/experiment/monitor.py`): after each episode it checks the trace for
the signatures above (one non-success reason for every episode so far; provider errors; invalid System 2 replies;
repeated calls) and writes alerts to `<run>/monitor.jsonl`. A live run stops early on a systematic failure. It reads
traces and termination reasons only, never reward or outcomes.

**What is not built here, on purpose: Analyze, Plan, Execute.** They belong to Substrate as the manager (§10), with
the knowledge in graphboard and Morphogen as the judge:
- **Analyze:** match alerts to a diagnosis (the table above is the first entries of that knowledge).
- **Plan:** a generator writes the fix as a new version: a patch for a harness edit, a new pinned skill for a skill
  edit.
- **Execute:** Substrate applies it behind its gates by changing a pin, never by editing a running version.
- **Judge:** Morphogen compares the candidate with the current version on the same seeds (harness edit), or on
  held-out episodes after recalibration (skill edit). A person approves anything touching the objective.

**What the harness exposes for that** (the contract; see `docs/integrations/substrate-note.md`, "Run monitoring and
controls"): alerts as events, run status and stop, rerun given seeds, and run a candidate version against the
current one. Every change arrives as a version, so the judge compares two fixed things.
