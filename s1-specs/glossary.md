# Glossary: the harness in reinforcement-learning terms (2026-12-07)

**Rule (the user, 2026-12-07):** use the standard RL and ML terms. The harness is not a new paradigm; it is a set of
architectures inside the old one: a ladder of policies with a deferral rule, plus the parked research (plan §0) as
other policy classes and learners that complement or compete. A harness name is kept only where the column on the
right says no standard term fits, and then it is defined here. Code names (`observer`, `gate`) stay; the specs and
the paper use the right-hand words.

| Harness word | Standard term | Note |
|---|---|---|
| environment | environment; a POMDP (hidden state, observations) | |
| observer | observation function on the agent side; feature map φ | |
| view (the rendering for a model) | observation representation; prompt format | in-distribution for the deciding model or not |
| skill | **option** (Sutton, Precup & Singh 1999): initiation set, intra-option policy, termination | triggers = initiation set; finish = termination |
| System 1, System 2 | fast (cheap) policy, slow (expensive) policy | dual-process names kept as labels for the two ends |
| the ladder or cascade (cache, rules, kNN, decision model, System 2, person) | a cascade of policies with **learning to defer** | each tier is a policy class |
| gate | deferral rule; selective prediction (abstain below a threshold) | |
| calibrated confidence | calibrated uncertainty estimate | |
| ε per risk level | a constraint in a **constrained MDP** | risk levels are its cost functions |
| handoff, escalation | deferral (to the next tier, or to a person) | |
| oracle step labels | expert actions; per-step supervision | |
| `pair_step` recording System 2 on System 1's states | **DAgger** (dataset aggregation): the expert labels the learner's own states | |
| compiling System 2 into System 1 | **policy distillation**, amortisation, behaviour cloning | the headline curve measures it |
| System 2 call rate | query cost (budgeted active learning) | |
| grader | reward function or reward model; verifier | empirical vs preference (feedback.md) |
| sealed evaluator | evaluation reward hidden from the policy | |
| certificate (calibration and test results) | policy evaluation with a confidence bound; **safe policy improvement** (high-confidence off-policy evaluation) | bound to policy × observation representation × grader × environment distribution |
| dev seeds, test seeds | training and held-out environment instances | generalisation, not memorisation |
| Morphogen, the judge | model selection and safe policy improvement, run adversarially | feedback.md §3 |
| generators (System 2, coding agents writing observers, controllers, questions) | policy search over programs; meta-learning of representations | |
| controller (`jump_gap`, `go_to`) | an option, or a hand-written policy | |
| stall monitor, progress | potential-based reward shaping (Ng, Harada & Russell 1999) | plan §2d |
| situations (plan §2a) | state abstraction (aggregated states) | |

**What is ours,** after the mapping (prior-art.md "What looks new"): options packaged as portable files with
their certificates; deferral calibrated per risk level as CMDP constraints; generators and judge kept apart, with the
objective a person's; System 2 writing the questions a cheaper model answers.
