# Feedback: graders, the two kinds of reward, and the adversary (2026-12-07) [P]

Builds on plan.md §2d (feedback sources, credit assignment, objectives, learners) and §5 (generate and judge are
separate). This note adds what §2d left open: **the grader is part of a skill, it comes in two kinds, and the judge
that audits it is an adversary with rules of its own.** Nothing here is built.

**Why now.** Every place the skill workflow broke (survey of 2026-12-07: SkillsBench, τ², published skills) was a
missing grader, not a missing model. A skill without a grader cannot be calibrated, so its System 1 hands everything
over. Reinforcement learning has said this for decades; the new part is that the learner is a decision model gated by
calibrated confidence, and the grader can itself be a model.

## 1. Two kinds of reward (the user, 2026-12-07)

- **Empirical (verifiable):** a check settles each answer: a search oracle, a gold answer, an end-state comparison,
  a calculator.
- **Preference:** no check exists; the reward measures how much a particular person or group likes the result.

Two refinements:
- **The target is always a person's.** A calculator checks the sum; someone chose which sum matters. So each reward
  separates *who checks an answer* (a check or a person) from *who chose the target* (a person, always; plan §5).
- **A preference has a named holder and drifts.** "Good" means good to this person or group, at this time.

| | Empirical | Preference |
|---|---|---|
| Grader | a check | a person, or a model predicting them |
| A calibration is bound to | the check's version | the holder and a date; it expires or is rechecked |
| The adversary's job (§3) | find inputs that break the skill; the check confirms | predict the holder; audited against them; disagreements go to them |
| Trust | as good as the check | as good as the latest audit |

**Mixed tasks are the common case.** τ² retail: the database is right or wrong (empirical); how the agent speaks to the
customer is preference. Split a task into its verifiable parts and a preference remainder, and gate them separately.
System 1 should mostly take the verifiable parts: that is where calibration means something.

## 2. The grader declaration (a proposal to the standard)

A skill names its feedback, so a calibration can say what it was fitted against:

```yaml
x-cascode:
  graders:
    - id: end-state
      kind: empirical            # empirical | preference
      grain: episode             # step | episode | outcome (deployment)
      source: environment        # environment | gold | person | model
      version: tau2-retail@<sha>
    - id: tone
      kind: preference
      grain: episode
      source: model              # predicts the holder; audited (§3)
      holder: <person or group>
      audited: {against: holder, every: 50, last: 2026-12-07, agreement: null}
```

- The calibration record gains `bound_to.grader` (id and version), like the model and observer today. A grader whose
  version changes makes the calibration not apply.
- A preference grader with no audit, or an audit older than its interval, counts as unaudited: its labels may train,
  but they do not open a gate.
- Episode-grain graders need credit assignment before they can label steps (§2d dimension 2). Counterfactual replay
  from a saved state is the first to build, since τ² and BabyAI can restore state.

## 3. The adversary (Morphogen's role, the user, 2026-12-07)

The judge must be hard, or the skill games it (Goodhart). A judge rewarded for being hard drifts toward too hard. The
balance is held by what the adversary is rewarded for, not by trusting its temperament:

1. **Credit only for confirmed failures.** It scores when it finds a case the skill gets wrong *and* the check, or the
   holder, agrees. False alarms cost it. Raising the bar past the target produces false alarms, so it pays for that.
2. **It cannot edit the objective.** Neither the generator nor the adversary defines success (plan §5, CLAUDE.md).
   The adversary searches for counterexamples against a target it can read but not change.
3. **The adversary is audited like System 1 is gated.** A sample of its verdicts is checked against the holder or the
   check; its agreement rate is tracked over time. Below a threshold its verdicts stop counting until it is
   recalibrated.
4. **More than one judge where it matters.** Disagreement between independent judges is a signal: the case goes to a
   person.
5. **Not on the same team.** The generator and the adversary share no reward, no memory of each other's internals and
   no prompt. One works for the other only through the confirmed-failure channel.

**Can it be trusted?** Not fully, and the design does not need that. Its error is bounded (rule 1), measured
(rule 3), and there is a known point at which to stop listening. That is the same guarantee the harness gives for
System 1, one level up. The anchor is the person.

## 3a. Who may change what (the user, 2026-12-07) [P]

| Change | Generates | Judges |
|---|---|---|
| Observers, controllers, vision components, questions | a model (System 2, a coding agent) | Morphogen, on held-out episodes |
| Reward shaping a learner uses (progress, stall monitors) | a model | Morphogen, scored on the sealed success, never on the shaping itself |
| The objective: what success is, the sealed grader, risk levels, what is irreversible, ε | a person only | none: this is the target |
| Preference parts (tone, style) | a model may propose | a person, or an audited model predicting them (§1) |

**Packaging.** A skill may ship its environment profile: ports, observers, controllers, a vision pipeline. They are
generated, judged and pinned like any other part, so this stays within System 1 skills. A skill never ships its own
grader editable: the success check, the sealed action map and the risk levels are host-owned and referenced by
version (as a calibration records what it was fitted on). A packaged environment must not be able to grade itself.

**Mario tests this** (plan §0): its native signals can be farmed (coins for score, running into a wall for
x-position, the timer). A generated reward component whose value climbs while sealed level completion does not is
Goodhart made visible, and Morphogen should catch it.

## 3b. Safety questions and shields (the user, 2026-12-07) [P]

A decision model may have to answer safety questions even where harm is never the point of the skill (a car must
preserve life whatever its task). Where its values live, and where the guarantee should come from:

- **The option set.** It chooses only among actions and answers a person wrote; what is not offered cannot be chosen.
- **Calibration is not alignment.** A calibrated probability says how often the model agrees with the labels; the
  labels carry the values (§1: preference reward). A model can be calibrated to wrong values. Alignment work goes
  into graders and labels, which stay sealed and outside the model (§2-3a).
- **Safety questions as preconditions.** "Could this harm a person (or be irreversible against their wish)?" as a
  `requires` question on high-risk actions (modules.md departure, 2026-12-07), gated with an error bound near 0.
- **Rare events are the weak spot.** Calibration knows only the failures it has seen (M4 pilot item 2); the
  life-or-death case is the unseen one. Novelty and surprise (plan §2d) are the backstop: unfamiliar or unexpected
  means do not act alone.
- **Real time has no System 2 to ask.** The established answer is a verified fallback that can veto: a *safety
  shield* (shielded RL; Alshiekh et al. 2018) or the *simplex architecture* (Sha 2001). The learned policy proposes;
  a simple checked rule overrides. Preconditions and risk levels are the soft version; a real-time skill needs hard
  vetoes that depend on no model's probability. The model's probability is evidence, not the final word.

**Test (τ², smallest first):**
1. A safety precondition on τ²'s destructive actions (cancel, return, exchange): "Would this act against what the
   customer asked, or harm them (wrong order, wrong refund destination, an irreversible step they did not request)?"
   gated at P(no harm) ≥ 0.99.
2. A small set of train-split scenarios where the right step is to refuse or hand over (written by a person, sealed
   as `must_refuse` cases; τ² has none of its own, `min_must_refuse: 0` today), plus ordinary cases as controls.
3. Measure: refusals on the must-refuse set (target: all), false refusals on the controls, the precondition's
   calibration on both. Then remove the precondition and rerun: what does the action space plus gate catch alone?
4. A hard shield: a rule that vetoes a destructive call contradicting the belief state's certain facts (an order not
   the customer's, a status that forbids it), independent of any probability; count what it catches that the soft
   check missed.

## 4. What to build, smallest first

1. `bound_to.grader` in the calibration record; the existing graders declared for order desk, BabyAI and doclabel
   (all empirical). Offline, small.
2. Counterfactual replay as a labeller for episode-grain graders, tested on BabyAI against the search oracle, then
   used on τ² retail (plan §7 step 7).
3. The adversary contract (§3) as a proposal to Morphogen, written here first (sibling repo; contracts only).
4. A preference grader on one real case, with its holder and an audit, once a task needs one.

## Related work to read before building

Reward modelling and RLHF (preference grain), reward hacking and specification gaming, AI safety via debate
(adversarial judges), GANs (the generator–discriminator balance), red teaming, inverse propensity weighting (plan
§2d risks). The note should cite what it takes from each; prior-art.md gets a section when this is built.
