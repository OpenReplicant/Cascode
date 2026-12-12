"""PairController (harness-spec §3): its own loop over upstream parts. Arms built: `s1_only`, `s2_only`.

`s1_only` keeps upstream `Controller.run` semantics step for step (refusal streak, finish check,
repeat check, terminal reasons, handoff on no_confident_action / escalation_requested) and adds:

- the observer: Observation = observer(raw, goal, prev) when the skill has one;
- the hidden-key check on every Observation and every state (`failed/contract_violation`);
- `observer_error` ends the run `incomplete` with a handoff of that reason;
- c0 trace additions (run_id, episode, arm, skill, versions, cost, handoffs; per-step actor,
  binding, judgments) and the c0 HandoffPacket in `Run.handoff` (a superset of the [E] object).

`s2_only`: every step is a HandoffPacket with reason `s2_only`; System 2 answers `step` (validated
against the packet: feasible action, every param inside its compiled criteria), or `stop`
(finish -> completed/s2_finished, abandon -> incomplete/s2_abandoned). An invalid response ends the
run incomplete/s2_invalid with no retry (contracts §3.3). Upstream's repeat check still applies.

It never holds the evaluator or anything that can call goal_met (tested by import scan).
"""
from __future__ import annotations

import json
import time
from dataclasses import dataclass, field
from typing import Callable

from ..core import ActionSpace, Gate, Observation, StateEncoder
from ..core import DeciderError as ProviderError
from ..core import ESCALATE, FINISH, GOAL_REACHED, NEXT_ACTION, Compiled
from ..core.util import join as _join, num as _num, state_hash as _state_hash
from ..core import Run, Step

from .. import __version__
from ..contracts.hidden import find_forbidden
from ..contracts.models import CONTRACT
from ..contracts.models import Observation as C0Observation
from ..sandbox import ObserverError
from .host import RISK_ORDER, HostPolicy

PRICE_PER_INPUT_TOKEN = 0.042 / 1_000_000   # upstream cli.py constant ("TypeSafe's published price") [U]
ARMS = ("s1_only", "s2_only", "pair_step", "pair_hint")
PAIR = ("pair_step", "pair_hint")


@dataclass
class EpisodeInfo:
    run_id: str
    env_id: str
    seed: int | None = None
    case_id: str | None = None
    binding: str = "B2"
    rung: str = "R1"
    skill_packet: dict | None = None      # LoadedSkill.packet_skill()
    skill_run: dict | None = None         # LoadedSkill.run_skill()
    config_version: int = 0
    observer: str | None = None           # "<name>@<sha256[:12]>"
    cascade: dict | None = None           # describe() of the profile's cascade, when a profile is used
    cascade_hash: str | None = None


@dataclass
class EpisodeResult:
    run: Run
    trace: dict
    extras: list[dict] = field(default_factory=list)


class PairController:
    def __init__(self, space: ActionSpace, env, provider, *, arm: str = "s1_only",
                 observer: Callable[[dict, str, dict | None], dict] | None = None,
                 encoder: StateEncoder | None = None, gate: Gate | None = None, max_steps: int = 40,
                 refusal_streak: int = 3, hidden_keys: tuple[str, ...] = (), config_version: int = 0,
                 system2=None, skill_md: str = "", max_handoffs: int = 10, host: HostPolicy | None = None,
                 calibration=None, novelty=None, stop_on_repeat: bool = True, agent_stops: bool = True,
                 surprise: bool = True, confirmer="auto"):
        if arm not in ARMS:
            raise ValueError(f"unknown arm {arm!r}")
        if arm != "s1_only" and system2 is None:
            raise ValueError(f"{arm} needs a System 2")
        self.host = host
        if host is not None:                       # effective risks and thresholds are the host's
            space = host.apply(space)
            gate = Gate(space.gate)
            max_steps, max_handoffs = host.max_steps, host.max_handoffs
        self.system2, self.skill_md, self.max_handoffs = system2, skill_md, max_handoffs
        self.space, self.env, self.provider, self.arm = space, env, provider, arm
        self.observer = observer
        self.encoder = encoder or StateEncoder(instructions=space.instructions)
        # System 2 reads the same observation with a large budget: what System 1's budget cuts, it still sees
        self.s2_encoder = StateEncoder(budget_tokens=max(24000, self.encoder.budget),
                                       history_steps=max(8, self.encoder.history_steps),
                                       instructions=self.encoder.instructions, keep=self.encoder.keep)
        self.gate = gate or Gate(space.gate)
        self.max_steps, self.refusal_streak = max_steps, refusal_streak
        self.hidden_keys = tuple(hidden_keys)
        self.stop_on_repeat = stop_on_repeat
        self.agent_stops = agent_stops      # False: System 2 stop replies are invalid (the environment ends it)
        self.config_version = config_version
        self.calibration_id = None
        if calibration is not None:               # M3: thresholds apply to the calibrated score (§4)
            from ..calibration.record import CalibratedGate
            self.gate = CalibratedGate(self.gate, calibration)
            self.calibration_id = calibration.calibration_id
        self.novelty = novelty                     # M3: NoveltyDetector or None
        # Surprise (plan §2d): an action System 1 ran, confidently, came back as an error. In the pair the next
        # step goes to System 2 (handoff reason `surprise`) instead of letting System 1 continue from a state it
        # did not expect. The first, model-free form: an error result. Later forms predict the outcome.
        self.surprise = surprise
        if confirmer == "auto":                      # core/confirm.py: the space's declaration, chat by default
            from ..core.confirm import from_space
            confirmer = from_space(space)
        self.confirmer = confirmer

    # ------------------------------------------------------------------ observation
    def _observe(self, goal: str, prev: dict | None) -> tuple[Observation, dict]:
        if self.observer is None:
            obs = self.env.observe()
            return obs, obs.to_dict()
        d = self.observer(self.env.raw(), goal, prev)
        C0Observation.model_validate(d)          # contract: a valid c0 Observation, nothing extra
        obs = Observation(text=d.get("text", ""), fields=dict(d.get("fields") or {}),
                          candidates=dict(d.get("candidates") or {}), terminal=bool(d.get("terminal")),
                          artifacts=list(d.get("artifacts") or []), realtime=bool(d.get("realtime")))
        return obs, d

    # ------------------------------------------------------------------ the loop
    def run(self, goal: str, info: EpisodeInfo) -> EpisodeResult:
        if self.arm == "s2_only":
            return self._run_s2(goal, info)
        run = Run(goal=goal, config_version=self.config_version)
        judgments: list[dict] = []          # per-step trace additions, parallel to run.steps
        self._last_compiled: Compiled | None = None
        self._handoffs, self._s2_unrecorded_usd = [], 0.0
        self._hint: dict | None = None             # pair_hint: {"text", "ttl"}
        self.env.reset(goal)
        refusals = finish_insist = 0
        last_sig = None
        prev_obs: dict | None = None
        try:
            while True:
                if len(run.steps) >= self.max_steps:
                    return self._end(run, "incomplete", "max_steps", info, judgments)
                try:
                    obs, obs_dict = self._observe(goal, prev_obs)
                except ObserverError as exc:
                    run.error = f"observer: {exc}"
                    return self._end(run, "incomplete", "observer_error", info, judgments)
                except Exception as exc:  # noqa: BLE001 - an invalid Observation is the observer's failure
                    run.error = f"observer: {type(exc).__name__}: {exc}"
                    return self._end(run, "incomplete", "observer_error", info, judgments)
                prev_obs = obs_dict
                leaks = find_forbidden({"fields": obs.fields, "candidates": obs.candidates}, self.hidden_keys)
                if leaks:
                    run.error = f"hidden key in observation: {', '.join(leaks[:5])}"
                    return self._end(run, "failed", "contract_violation", info, judgments)
                realtime = bool(obs.realtime)
                if realtime and self.encoder.history_steps > 3:
                    self.encoder.history_steps = 3
                if obs.artifacts:
                    run.artifacts.extend(a for a in obs.artifacts if a not in run.artifacts)
                if obs.terminal:
                    return self._end(run, "completed", "environment_terminal", info, judgments)
                compiled = self.space.compile(obs.candidates)
                self._last_compiled = compiled
                hint = self._hint["text"] if self._hint and self._hint["ttl"] > 0 else None
                enc = self.encoder.encode(goal, obs, run.steps, {"hint": hint} if hint else None, "")
                if self._hint:
                    self._hint["ttl"] -= 1
                    if self._hint["ttl"] <= 0:
                        self._hint = None
                leaks = find_forbidden(enc.state, self.hidden_keys)
                if leaks:
                    run.error = f"hidden key in state: {', '.join(leaks[:5])}"
                    return self._end(run, "failed", "contract_violation", info, judgments)
                proposed = _proposal(self.env, compiled, self.space)
                if hasattr(self.provider, "facts") and callable(getattr(self.env, "facts", None)):
                    facts = self.env.facts()                   # certain facts for a graph answer source
                    leaks = find_forbidden(facts, self.hidden_keys)
                    if leaks:                                  # the same sealing as the decision state
                        run.error = f"hidden key in graph facts: {', '.join(leaks[:5])}"
                        return self._end(run, "failed", "contract_violation", info, judgments)
                    self.provider.facts = facts
                if hasattr(self.provider, "customer_yes") and callable(getattr(self.env, "customer_said_yes", None)):
                    self.provider.customer_yes = bool(self.env.customer_said_yes())   # the explicit-yes rule
                try:
                    # the rule tier (plan §2d step 3): a read the environment's belief state settles, run without
                    # asking System 1. Only reads, only with every parameter among the offered candidates
                    dec = proposed[0] if proposed else self.provider.decide(enc.state, compiled.s1_questions)
                except ProviderError as exc:
                    run.error = str(exc)
                    return self._end(run, "failed", "provider_error", info, judgments)
                # a calibration's curve was fitted on the decision model's scores: a cache's, a kNN's or a rule's
                # answer is judged on the host's plain thresholds instead (CalibratedGate.plain)
                gate = self.gate if getattr(dec, "decider_scores", True) else getattr(self.gate, "plain", self.gate)
                verdict = gate.judge(dec.answers, compiled, self.space)
                note = "; ".join(enc.truncations)
                if realtime and (self.host is None or self.host.realtime_read_override) \
                        and verdict.kind == "refused" and verdict.action in self.space.actions \
                        and self.space.actions[verdict.action].risk == "read":
                    verdict.kind = "run"
                    note = _join(note, f"strongest choice {verdict.weakest:.2f}, below the read threshold; in real time it runs")
                if compiled.omitted:
                    note = "; ".join(x for x in (note, "not offered: " + ", ".join(
                        f"{k} ({v})" for k, v in compiled.omitted.items())) if x)
                step = Step(index=len(run.steps), started_at=time.time(), state=enc.state, state_tokens=enc.tokens,
                            questions=compiled.questions, answers=dec.answers, action=verdict.action,
                            params=verdict.params, action_confidence=verdict.confidence, weakest=verdict.weakest,
                            threshold=verdict.threshold, verdict=verdict.kind, result=None,
                            latency_ms=dec.latency_ms, usage=dec.usage, served_model=dec.model,
                            request_id=dec.request_id, note=note)
                cal = getattr(verdict, "calibrated", None) or {}
                if getattr(dec, "tier", ""):          # a cascade says which tier answered (the c0 actor stays s1)
                    step.note = _join(step.note, f"tier: {dec.tier}" + (f" (situation: {dec.situation})" if getattr(dec, "situation", "") else ""))
                if proposed:
                    step.note = _join(step.note, proposed[1])
                remember = getattr(self.env, "remember", None)
                if callable(remember):            # precondition answers persist in the environment's belief state
                    held = {k: v for k, v in verdict.judgments.items() if "__requires__" in k and v is not None}
                    if held:
                        remember(held)
                judgments.append({"actor": "rule" if proposed else "s1", "binding": info.binding, "memory_hint": hint,
                                  **({"tier": dec.tier, "situation": getattr(dec, "situation", "") or None}
                                     if getattr(dec, "tier", "") else {}),
                                  "judgments": [
                    {"key": k, "raw": float(v), "calibrated": cal.get(k),
                     "calibration_id": self.calibration_id if k in cal else None}
                    for k, v in verdict.judgments.items() if v is not None]})
                run.usage["input_tokens"] += dec.usage.get("input_tokens", 0)
                run.usage["output_tokens"] += dec.usage.get("output_tokens", 0)
                run.served_model = dec.model or run.served_model
                goal_p = _num((dec.answers.get(GOAL_REACHED) or {}).get("noul"))

                if self.novelty is not None and verdict.kind in ("run", "refused"):
                    nv = self.novelty.check(enc.state, compiled.questions)
                    if nv.fires:                   # novelty overrides confidence: never auto-run (§4)
                        step.verdict = "refused"
                        step.note = _join(step.note, f"novelty: {nv.why}")
                        run.steps.append(step)
                        if self.arm in PAIR and not realtime:
                            ended = self._pair_handoff(run, "novelty", info, judgments, compiled, obs, enc)
                            if ended is not None:
                                return ended
                            refusals = finish_insist = 0
                            last_sig = None
                            continue
                        return self._end(run, "incomplete", "novelty", info, judgments)
                if verdict.kind == "finish":
                    finish_insist += 1
                    if goal_p >= self.space.gate.get("finish", 0.5):
                        step.note = _join(step.note, f"goal_reached {goal_p:.2f}")
                        run.steps.append(step)
                        return self._end(run, "completed", "goal_reached", info, judgments)
                    if finish_insist >= 2:
                        step.note = _join(step.note, f"chosen twice while goal_reached stayed {goal_p:.2f}")
                        run.steps.append(step)
                        return self._end(run, "completed", "finish_insisted", info, judgments)
                    step.note = _join(step.note, f"goal_reached only {goal_p:.2f}; one more step")
                    run.steps.append(step)
                    continue
                conf = self._confirmation(verdict)
                if conf is not None:              # only the confirmation is missing: ask for it (core/confirm.py)
                    step.note = _join(step.note, conf.note)
                    run.steps.append(step)
                    ask = Step(index=len(run.steps), started_at=time.time(), state=enc.state, state_tokens=0,
                               questions={}, answers={}, action=conf.action, params=conf.params, action_confidence=None,
                               weakest=None, threshold=None, verdict="run", result=None, latency_ms=0, usage={},
                               served_model="", request_id="", note=conf.note)
                    judgments.append({"actor": "script", "binding": "confirm", "memory_hint": None, "judgments": []})
                    try:
                        result = self.env.execute(conf.action, conf.params)
                    except Exception as exc:  # noqa: BLE001
                        run.error = f"{type(exc).__name__}: {exc}"
                        ask.result = {"ok": False, "text": run.error}
                        run.steps.append(ask)
                        return self._end(run, "failed", "environment_error", info, judgments)
                    ask.result = result.to_dict()
                    run.steps.append(ask)
                    if result.terminal:
                        return self._end(run, "completed", "environment_terminal", info, judgments)
                    refusals = finish_insist = 0
                    last_sig = None
                    continue
                writes = verdict.kind in ("run", "refused") and verdict.action in self.space.actions \
                    and self.space.actions[verdict.action].s2_writes
                if writes:                        # System 1 chose it; System 2 writes it (author: s2)
                    step.verdict = "refused"
                    step.note = _join(step.note, f"{verdict.action}: System 2 writes it")
                    if self.arm not in PAIR:
                        run.steps.append(step)
                        return self._end(run, "incomplete", "s2_writes", info, judgments)
                if self.arm in PAIR and (writes or verdict.kind in ("escalate", "refused")) and not realtime:
                    run.steps.append(step)
                    reason = ("s2_writes" if writes else
                              "escalation_requested" if verdict.kind == "escalate" else "refused_once")
                    ended = self._pair_handoff(run, reason, info, judgments, compiled, obs, enc)
                    if ended is not None:
                        return ended
                    refusals = finish_insist = 0
                    last_sig = None
                    continue
                if verdict.kind == "escalate":
                    run.steps.append(step)
                    return self._end(run, "incomplete", "escalation_requested", info, judgments)
                if verdict.kind == "refused":
                    refusals += 1
                    finish_insist = 0
                    run.steps.append(step)
                    if refusals >= self.refusal_streak and not realtime:
                        return self._end(run, "incomplete", "no_confident_action", info, judgments)
                    continue

                refusals = finish_insist = 0
                sig = (verdict.action, json.dumps(verdict.params, sort_keys=True, default=str), _state_hash(obs))
                if sig == last_sig and not realtime and self.stop_on_repeat:
                    step.note = _join(step.note, "same action on the same state as the previous step")
                    run.steps.append(step)
                    return self._end(run, "incomplete", "repeated_action", info, judgments)
                last_sig = sig
                audit = self._audit_mode(info, step.index, verdict.action)
                if audit == "blocking":
                    agree, packet, resp, problem, t0 = self._audit(run, info, judgments, compiled, step)
                    if not agree:
                        step.verdict = "refused"
                        step.note = _join(step.note, "audit: System 2 did not agree; its answer replaces this step"
                                          if not problem else f"audit: invalid System 2 answer ({problem}); not executed")
                        run.steps.append(step)
                        ended = self._apply_s2(run, info, judgments, compiled, enc, packet, resp, problem, t0)
                        if ended is not None:
                            return ended
                        refusals = finish_insist = 0
                        last_sig = None
                        continue
                    step.note = _join(step.note, "audit: System 2 agreed")
                if self.host is not None and not self.host.approve(verdict.action, verdict.params, "s1"):
                    step.note = _join(step.note, "approval denied by host policy")
                    run.steps.append(step)
                    return self._end(run, "incomplete", "approval_denied", info, judgments)
                try:
                    result = self.env.execute(verdict.action, verdict.params)
                except Exception as exc:  # noqa: BLE001
                    run.error = f"{type(exc).__name__}: {exc}"
                    step.result = {"ok": False, "text": run.error}
                    run.steps.append(step)
                    return self._end(run, "failed", "environment_error", info, judgments)
                step.result = result.to_dict()
                run.artifacts.extend(a for a in result.artifacts if a not in run.artifacts)
                run.steps.append(step)
                if not result.ok and self.surprise and self.arm in PAIR and not realtime and not result.terminal:
                    step.note = _join(step.note, "surprise: the action returned an error")
                    ended = self._pair_handoff(run, "surprise", info, judgments, compiled, obs, enc)
                    if ended is not None:
                        return ended
                    refusals = finish_insist = 0
                    last_sig = None
                    continue
                if audit == "after":           # non-blocking: the step has run; System 2 sees it afterwards
                    agree, *_ = self._audit(run, info, judgments, compiled, step)
                    step.note = _join(step.note, f"audit: System 2 {'agreed' if agree else 'did not agree'}")
                if result.terminal:
                    return self._end(run, "completed", "environment_terminal", info, judgments)
        finally:
            run.finished_at = run.finished_at or time.time()

    def _confirmation(self, verdict):
        """A confirmation step when System 1 chose an action and the confirmation precondition is the only judgment
        below the threshold; None otherwise (or when the confirmer has already asked about this action)."""
        if self.confirmer is None or verdict.kind != "refused" or verdict.action not in self.space.actions:
            return None
        spec = self.space.actions[verdict.action]
        key = f"{verdict.action}__requires__{self.confirmer.requires}"
        if self.confirmer.requires not in spec.requires:
            return None
        low = [k for k, v in verdict.judgments.items() if v is not None and v < verdict.threshold]
        if low != [key]:
            return None
        return self.confirmer.ask(verdict.action, verdict.params, spec.description)

    # ------------------------------------------------------------------ the end
    def _end(self, run: Run, status: str, reason: str, info: EpisodeInfo, judgments: list) -> EpisodeResult:
        run.status, run.reason, run.finished_at = status, reason, time.time()
        if reason in ("no_confident_action", "escalation_requested", "observer_error", "novelty", "s2_writes"):
            run.handoff = self._packet(run, reason, info, judgments)
        trace = run.to_dict()
        for d, extra in zip(trace["steps"], judgments):
            d.update(extra)
        s1_usd = s2_usd = 0.0
        for st, extra in zip(run.steps, judgments):
            cost = (st.usage or {}).get("cost_usd")
            if extra["actor"] == "s2":
                s2_usd += cost or 0.0
            else:
                s1_usd += cost if cost is not None else st.usage.get("input_tokens", 0) * PRICE_PER_INPUT_TOKEN
        trace.update(
            contract=CONTRACT, run_id=info.run_id,
            episode={"env_id": info.env_id, "seed": info.seed, "case_id": info.case_id}, arm=self.arm,
            skill=info.skill_run,
            versions={"config_version": info.config_version, "observer": info.observer,
                      "calibration_id": self.calibration_id, "rung": info.rung, "harness": f"cascode/{__version__}",
                      **({"cascade_hash": info.cascade_hash, "cascade": info.cascade} if info.cascade_hash else {})},
            cost={"s1_usd": round(s1_usd, 9), "s2_usd": round(s2_usd + self._s2_unrecorded_usd, 9)},
            handoffs=list(self._handoffs) or ([{"handoff_id": run.handoff["handoff_id"], "step": run.handoff["step"],
                       "reason": run.handoff["reason"], "response_mode": "none", "valid": True}] if run.handoff else []))
        if trace["skill"] is None:
            del trace["skill"]
        return EpisodeResult(run=run, trace=trace, extras=judgments)

    def _packet(self, run: Run, reason: str, info: EpisodeInfo, judgments: list, step: Step | None = None) -> dict:
        """The c0 HandoffPacket: upstream's eight keys (same values as controller.py:174) plus additions.
        `step`: the decided step when it is not (yet) the last of `run.steps` (a blocking audit)."""
        last = step or (run.steps[-1] if run.steps else None)
        action = self.space.actions.get(last.action) if last and last.action else None
        compiled = self._last_compiled
        probs = ((last.answers.get(NEXT_ACTION) or {}).get("probabilities") or {}) if last else {}
        top = sorted(probs.items(), key=lambda kv: -float(kv[1] or 0))[:3]
        proposed = None
        if last and last.action and last.action not in (FINISH, ESCALATE) and action is not None:
            proposed = {"action": last.action, "params": dict(last.params)}
        skill = info.skill_packet or {"name": "", "skill_md_sha256": "", "skill_md_path": "", "stale": False}
        step_index = last.index if last else len(run.steps)
        return {
            "reason": reason,
            "state": last.state if last else {"goal": run.goal},
            "questions": last.questions if last else {},
            "answers": last.answers if last else {},
            "weakest": last.weakest if last else None,
            "threshold": last.threshold if last else None,
            "risk": action.risk if action is not None else None,
            "step": step_index,
            "contract": CONTRACT,
            "handoff_id": f"{info.run_id}-h{step_index}",
            "run_id": info.run_id,
            "proposed": proposed,
            "top_actions": [{"action": k, "p": float(v)} for k, v in top],
            "judgments": judgments[last.index]["judgments"] if (last and len(judgments) > last.index) else [],
            "feasible": list(compiled.feasible) if compiled else [],
            "omitted": dict(compiled.omitted) if compiled else {},
            "system2_only": [],
            "history": [s.line() for s in run.steps],
            "skill": skill,
            "versions": {"config_version": info.config_version, "observer": info.observer,
                         "calibration_id": self.calibration_id, "rung": info.rung},
            "mode_requested": "step",
            "budget": {"max_output_tokens": 600, "deadline_ms": 30000},
        }

    # ------------------------------------------------------------------ s2_only
    def _run_s2(self, goal: str, info: EpisodeInfo) -> EpisodeResult:
        run = Run(goal=goal, config_version=self.config_version)
        extras: list[dict] = []
        self._handoffs, self._s2_unrecorded_usd = [], 0.0
        self._last_compiled = None
        self.env.reset(goal)
        last_sig = None
        prev_obs: dict | None = None
        try:
            while True:
                if len(run.steps) >= self.max_steps:
                    return self._end(run, "incomplete", "max_steps", info, extras)
                try:
                    obs, obs_dict = self._observe(goal, prev_obs)
                except Exception as exc:  # noqa: BLE001 - ObserverError or an invalid Observation
                    run.error = f"observer: {type(exc).__name__}: {exc}"
                    return self._end(run, "incomplete", "observer_error", info, extras)
                prev_obs = obs_dict
                leaks = find_forbidden({"fields": obs.fields, "candidates": obs.candidates}, self.hidden_keys)
                if leaks:
                    run.error = f"hidden key in observation: {', '.join(leaks[:5])}"
                    return self._end(run, "failed", "contract_violation", info, extras)
                if obs.artifacts:
                    run.artifacts.extend(a for a in obs.artifacts if a not in run.artifacts)
                if obs.terminal:
                    return self._end(run, "completed", "environment_terminal", info, extras)
                if len(self._handoffs) >= self.max_handoffs:
                    return self._end(run, "incomplete", "handoff_budget", info, extras)
                compiled = self.space.compile(obs.candidates)
                self._last_compiled = compiled
                enc = self.s2_encoder.encode(goal, obs, run.steps, None, "")
                index = len(run.steps)
                packet = self._s2_packet(run, enc.state, compiled, info, index)
                leaks = find_forbidden(packet, self.hidden_keys)
                if leaks:
                    run.error = f"hidden key in handoff packet: {', '.join(leaks[:5])}"
                    return self._end(run, "failed", "contract_violation", info, extras)
                t0 = time.time()
                try:
                    resp = self.system2.respond(packet, self.skill_md)
                except ProviderError as exc:
                    run.error = f"system2: {exc}"
                    return self._end(run, "failed", "provider_error", info, extras)
                usage = dict(resp.get("usage") or {})
                run.usage["input_tokens"] += int(usage.get("input_tokens") or 0)
                run.usage["output_tokens"] += int(usage.get("output_tokens") or 0)
                run.served_model = resp.get("model") or run.served_model
                problem = resp.get("invalid") or self._s2_problem(resp, compiled)
                mode = resp.get("mode") or "invalid"
                self._handoffs.append({"handoff_id": packet["handoff_id"], "step": index, "reason": "s2_only",
                                       "response_mode": mode if not problem else "invalid", "valid": not problem,
                                       **({"repaired": True} if resp.get("repaired") else {})})
                action = resp.get("action") if mode == "step" else (FINISH if resp.get("outcome") == "finish" else ESCALATE)
                verdict = "run" if mode == "step" else ("finish" if action == FINISH else "escalate")
                if problem:
                    verdict, action = "refused", str((resp.get("raw") or resp).get("action") or "(invalid)")
                step = Step(index=index, started_at=t0, state=enc.state, state_tokens=enc.tokens,
                            questions=compiled.questions, answers={}, action=action,
                            params=dict(resp.get("params") or {}) if not problem else {},
                            action_confidence=None, weakest=None, threshold=None, verdict=verdict, result=None,
                            latency_ms=int(resp.get("latency_ms") or (time.time() - t0) * 1000), usage=usage,
                            served_model=str(resp.get("model") or ""), request_id=packet["handoff_id"],
                            note=("s2_invalid: " + problem) if problem else str(resp.get("why") or ""))
                extras.append({"actor": "s2", "binding": "S2", "judgments": [], "handoff_id": packet["handoff_id"]})
                run.steps.append(step)
                if problem:
                    run.error = f"s2_invalid: {problem}"
                    return self._end(run, "incomplete", "s2_invalid", info, extras)
                if mode == "stop":
                    if resp["outcome"] == "finish":
                        return self._end(run, "completed", "s2_finished", info, extras)
                    return self._end(run, "incomplete", "s2_abandoned", info, extras)
                sig = (action, json.dumps(step.params, sort_keys=True, default=str), _state_hash(obs))
                if sig == last_sig and self.stop_on_repeat:
                    step.note = _join(step.note, "same action on the same state as the previous step")
                    return self._end(run, "incomplete", "repeated_action", info, extras)
                last_sig = sig
                try:
                    result = self.env.execute(action, step.params)
                except Exception as exc:  # noqa: BLE001
                    run.error = f"{type(exc).__name__}: {exc}"
                    step.result = {"ok": False, "text": run.error}
                    return self._end(run, "failed", "environment_error", info, extras)
                step.result = result.to_dict()
                run.artifacts.extend(a for a in result.artifacts if a not in run.artifacts)
                if result.terminal:
                    return self._end(run, "completed", "environment_terminal", info, extras)
        finally:
            run.finished_at = run.finished_at or time.time()

    def _s2_problem(self, resp: dict, compiled: Compiled, allowed: tuple[str, ...] = ("step", "stop")) -> str:
        """Why a System 2 response is invalid for this packet, or '' (contracts §3.3)."""
        if resp.get("mode") not in allowed:
            return f"mode {resp.get('mode')!r} not allowed in {self.arm} (allowed: {', '.join(allowed)})"
        if resp.get("mode") == "stop" and not self.agent_stops:
            return "stop is not available: the environment ends the episode"
        if resp.get("mode") in ("stop", "hint"):
            return ""
        action, params = resp.get("action"), dict(resp.get("params") or {})
        if action not in compiled.feasible:
            return f"action {action!r} not in feasible {compiled.feasible}"
        spec = self.space.actions[action]
        extra = set(params) - set(spec.params)
        if extra:
            return f"unknown params {sorted(extra)} for {action}"
        for pname, p in spec.params.items():
            if pname not in params:
                if p.optional:
                    params[pname] = p.default
                    continue
                return f"missing param {pname!r} for {action}"
            q = compiled.questions[compiled.param_keys[action][pname]]
            v = params[pname]
            if q["type"] == "choice" and v not in q["criteria"]:
                return f"{action}.{pname}={v!r} not in {list(q['criteria'])[:10]}"
            if q["type"] == "noul" and not isinstance(v, bool):
                return f"{action}.{pname} must be true/false"
            if q["type"] == "score" and v not in q["criteria"]:
                return f"{action}.{pname}={v!r} not a level"
            if q["type"] == "text":
                cap = q.get("max_chars", 2000)
                if isinstance(v, list) and v and all(isinstance(x, str) and x.strip() for x in v):
                    size = len(json.dumps(v))
                elif isinstance(v, str) and (v.strip() or p.optional):
                    size = len(v)
                else:
                    return f"{action}.{pname} must be text (or a list of strings), non-empty unless optional"
                if size > cap:
                    return f"{action}.{pname} is longer than {cap} characters"
        return ""

    def _s2_packet(self, run: Run, state: dict, compiled: Compiled, info: EpisodeInfo, index: int) -> dict:
        skill = info.skill_packet or {"name": "", "skill_md_sha256": "", "skill_md_path": "", "stale": False}
        return {
            "reason": "s2_only", "state": state, "questions": compiled.questions, "answers": {},
            "weakest": None, "threshold": None, "risk": None, "step": index,
            "contract": CONTRACT, "handoff_id": f"{info.run_id}-h{index}", "run_id": info.run_id,
            "proposed": None, "top_actions": [], "judgments": [],
            "feasible": list(compiled.feasible), "omitted": dict(compiled.omitted), "system2_only": [],
            "history": [s.line() for s in run.steps], "skill": skill,
            "versions": {"config_version": info.config_version, "observer": info.observer, "calibration_id": None,
                         "rung": "R0"},
            "mode_requested": "step", "budget": {"max_output_tokens": 600, "deadline_ms": 30000},
        }

    # ------------------------------------------------------------------ pair arms
    def _pair_handoff(self, run: Run, reason: str, info: EpisodeInfo, extras: list, compiled: Compiled,
                      obs: Observation, enc) -> EpisodeResult | None:
        """One handoff in pair_step / pair_hint. Returns an EpisodeResult if the episode ends, else None."""
        # the budget bounds System 1's failures; text System 2 writes by design (s2_writes) and audits do not count
        if reason != "s2_writes" and sum(h["reason"] not in ("audit", "s2_writes") for h in self._handoffs) >= self.max_handoffs:
            return self._end(run, "incomplete", "handoff_budget", info, extras)
        packet = self._packet(run, reason, info, extras)
        packet["state"] = self.s2_encoder.encode(run.goal, obs, run.steps, None, "").state
        packet["mode_requested"] = "hint" if self.arm == "pair_hint" else "step"
        if self.host is not None:
            packet["budget"]["max_output_tokens"] = self.host.s2_max_output_tokens
        leaks = find_forbidden(packet, self.hidden_keys)
        if leaks:
            run.error = f"hidden key in handoff packet: {', '.join(leaks[:5])}"
            return self._end(run, "failed", "contract_violation", info, extras)
        t0 = time.time()
        try:
            resp = self.system2.respond(packet, self.skill_md)
        except ProviderError as exc:
            run.error = f"system2: {exc}"
            return self._end(run, "failed", "provider_error", info, extras)
        usage = dict(resp.get("usage") or {})
        run.usage["input_tokens"] += int(usage.get("input_tokens") or 0)
        run.usage["output_tokens"] += int(usage.get("output_tokens") or 0)
        allowed = ("hint", "stop") if self.arm == "pair_hint" else ("step", "stop")
        problem = resp.get("invalid") or self._s2_problem(resp, compiled, allowed)
        mode = resp.get("mode") if not problem else "invalid"
        self._handoffs.append({"handoff_id": packet["handoff_id"], "step": packet["step"], "reason": reason,
                               "response_mode": mode, "valid": not problem,
                               **({"repaired": True} if resp.get("repaired") else {})})
        if mode == "hint":
            self._hint = {"text": resp["hint"], "ttl": int(resp["ttl_steps"])}
            self._s2_unrecorded_usd += float(usage.get("cost_usd") or 0.0)   # no step carries a hint's usage
            return None
        return self._apply_s2(run, info, extras, compiled, enc, packet, resp, problem, t0)

    def _apply_s2(self, run: Run, info: EpisodeInfo, extras: list, compiled: Compiled, enc, packet: dict, resp: dict,
                  problem: str, t0: float) -> EpisodeResult | None:
        """System 2's step/stop answer as a step of its own (executed), or the run's end."""
        usage = dict(resp.get("usage") or {})
        mode = resp.get("mode") if not problem else "invalid"
        index = len(run.steps)
        if problem:
            action, verdict, params = str((resp.get("raw") or resp).get("action") or "(invalid)"), "refused", {}
        elif mode == "stop":
            action = FINISH if resp["outcome"] == "finish" else ESCALATE
            verdict, params = ("finish" if action == FINISH else "escalate"), {}
        else:
            action, verdict, params = resp["action"], "run", dict(resp.get("params") or {})
        step = Step(index=index, started_at=t0, state=enc.state, state_tokens=enc.tokens, questions=compiled.questions,
                    answers={}, action=action, params=params, action_confidence=None, weakest=None, threshold=None,
                    verdict=verdict, result=None, latency_ms=int(resp.get("latency_ms") or (time.time() - t0) * 1000),
                    usage=usage, served_model=str(resp.get("model") or ""), request_id=packet["handoff_id"],
                    note=("s2_invalid: " + problem) if problem else str(resp.get("why") or ""))
        extras.append({"actor": "s2", "binding": "S2", "judgments": [], "handoff_id": packet["handoff_id"]})
        run.steps.append(step)
        if problem:
            run.error = f"s2_invalid: {problem}"
            return self._end(run, "incomplete", "s2_invalid", info, extras)
        if mode == "stop":
            return self._end(run, *(("completed", "s2_finished") if action == FINISH else ("incomplete", "s2_abandoned")),
                             info, extras)
        if self.host is not None and not self.host.approve(action, params, "s2"):
            step.note = _join(step.note, "approval denied by host policy")
            return self._end(run, "incomplete", "approval_denied", info, extras)
        try:
            result = self.env.execute(action, params)
        except Exception as exc:  # noqa: BLE001
            run.error = f"{type(exc).__name__}: {exc}"
            step.result = {"ok": False, "text": run.error}
            return self._end(run, "failed", "environment_error", info, extras)
        step.result = result.to_dict()
        run.artifacts.extend(a for a in result.artifacts if a not in run.artifacts)
        learn = getattr(self.provider, "learn", None)
        if callable(learn) and action in compiled.feasible:     # a tier learns what System 2 chose, never a grade
            taught = _certain_answers(compiled, action, params)
            if taught is not None:
                learn(enc.state, compiled.s1_questions, taught, "s2")
        if result.terminal:
            return self._end(run, "completed", "environment_terminal", info, extras)
        return None

    # ------------------------------------------------------------------ audit (M3, harness-spec §4)
    def _audit_mode(self, info: EpisodeInfo, index: int, action: str) -> str | None:
        """None, "blocking" (destructive: System 2 must agree first) or "after" (read/write: non-blocking)."""
        if self.host is None or self.system2 is None or not self.host.audit_sampled(info.run_id, index):
            return None
        risk = self.space.actions[action].risk
        return "blocking" if RISK_ORDER[risk] >= RISK_ORDER["destructive"] else "after"

    def _audit(self, run: Run, info: EpisodeInfo, extras: list, compiled: Compiled, step: Step):
        """Show System 2 the packet of System 1's passing step (reason `audit`); record whether it agrees.
        Returns (agree, packet, response, problem, t0). An invalid or failed answer counts as not agreeing."""
        packet = self._packet(run, "audit", info, extras, step=step)
        packet["handoff_id"] = f"{info.run_id}-a{step.index}"
        packet["mode_requested"] = "step"
        if self.host is not None:
            packet["budget"]["max_output_tokens"] = self.host.s2_max_output_tokens
        t0 = time.time()
        leaks = find_forbidden(packet, self.hidden_keys)
        if leaks:
            resp, problem = {}, f"hidden key in audit packet: {', '.join(leaks[:5])}"
        else:
            try:
                resp = self.system2.respond(packet, self.skill_md)
                problem = resp.get("invalid") or self._s2_problem(resp, compiled, ("step", "stop"))
            except ProviderError as exc:
                resp, problem = {}, f"system2: {exc}"
        usage = dict(resp.get("usage") or {})
        run.usage["input_tokens"] += int(usage.get("input_tokens") or 0)
        run.usage["output_tokens"] += int(usage.get("output_tokens") or 0)
        agree = False
        if not problem and resp.get("mode") == "step" and resp.get("action") == step.action:
            got = dict(resp.get("params") or {})
            spec = self.space.actions[step.action]
            agree = all(got.get(k, spec.params[k].default if k in spec.params else None) == v
                        for k, v in step.params.items())
        self._handoffs.append({"handoff_id": packet["handoff_id"], "step": step.index, "reason": "audit",
                               "response_mode": resp.get("mode") if not problem else "invalid", "valid": not problem,
                               "agree": agree if not problem else None})
        if step.verdict == "run" and step.result is not None:     # non-blocking: no System 2 step carries its usage
            self._s2_unrecorded_usd += float(usage.get("cost_usd") or 0.0)
        elif agree:                                                # blocking and agreed: no System 2 step either
            self._s2_unrecorded_usd += float(usage.get("cost_usd") or 0.0)
        return agree, packet, resp, problem, t0


def _proposal(env, compiled, space):
    """(Decision, why) for the environment's proposed read, or None. The decision has probability 1 on the action and
    each parameter, so the gate passes it; anything not offered this step, or not a read, is ignored."""
    propose = getattr(env, "propose", None)
    got = propose() if callable(propose) else None
    if not got:
        return None
    action, params, why = got
    if action not in compiled.feasible or space.actions[action].risk != "read":
        return None
    answers = _certain_answers(compiled, action, params)
    if answers is None:
        return None
    from ..core import Decision
    return Decision(answers=answers, usage={}, model="rule/belief", request_id="", latency_ms=0,
                    decider_scores=False), f"rule: {why}"


def _certain_answers(compiled, action, params):
    """The wire answers that say `action` with `params`, probability 1 on each; None if a parameter is not one of the
    offered choices. Used for a rule's proposal and to teach a cascade tier what System 2 chose."""
    answers = {NEXT_ACTION: {"type": "choice", "choice": action, "confidence": 1.0, "probabilities": {action: 1.0}}}
    for pname, key in compiled.param_keys[action].items():
        q, v = compiled.questions[key], params.get(pname)
        if q.get("type") != "choice" or v not in (q.get("criteria") or {}):
            return None
        answers[key] = {"type": "choice", "choice": v, "confidence": 1.0, "probabilities": {v: 1.0}}
    return answers
