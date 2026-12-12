"""Episode runner for the order desk: arms `s1_only` and `s2_only` over seeds.

Layout written under `out/`:
    traces/<run_id>.json        c0 trace, one per seed (validated against the c0 Run model)
    evaluator/outcomes.jsonl    sealed outcomes (the decision path never reads this directory)
    summary.json                aggregate counts only

Offline (default): System 1 = recorded policy (B2); System 2 = scripted oracle.
Live (`live=True`): System 1 = a chat model behind the decision interface (B6) or Jev (`s1_model="jev"`,
binding B1); System 2 = a chat model over OpenRouter. Keys come from the environment.
"""
from __future__ import annotations

import copy
import json
import os
import statistics
import threading
from collections import Counter
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

from ..core import Gate, StateEncoder
from ..core import RecordedDecider as RecordedProvider
from ..core import openrouter_decider as OpenRouterProvider
from ..core import Run

from .. import __version__
from ..bindings.chat_decision import ChatDecisionProvider
from ..contracts.models import Run as C0Run
from ..evaluator.sealed import SealedEvaluator
from ..loop.controller import EpisodeInfo, PairController
from ..loop.host import HostPolicy
from ..s2.client import OpenRouterSystem2, plan_system2
from .provenance import provenance
from ..sandbox import SandboxedObserver
from ..skill.contract_tests import run_contract_tests
from ..skill.loader import LoadedSkill, load
from . import envkit
from ..models import (DEFAULT_S1_MODEL, DEFAULT_S2_MODEL, NIM_CHAT, CostRecordingProvider,  # noqa: F401
                      _key, _served_model, bound_to, make_s1, make_s2, s1_model_id)
from .policies import always, noisy_plan_policy, noisy_policy, oracle_system2, plan_policy

REPO = Path(__file__).resolve().parents[2]
HOST_POLICY = REPO / "sealed" / "host-policy.yaml"
DEFAULT_SKILL = REPO / "skills" / "order-desk"
SEALED = REPO / "sealed" / "order-desk.actions.json"
POLICIES = ("perfect", "ship-0.3", "noisy")
class ContractTestFailure(RuntimeError):
    pass


class _EpisodeDecider:
    """The decision model a profile's cascade asks (`env.decider`). It forwards to the decider of the episode running on
    this thread (live: the one shared model; offline: that seed's recorded policy), so one cascade serves every episode."""

    def __init__(self, model: str):
        self.model = model
        self._local = threading.local()

    def use(self, inner) -> None:
        self._local.inner = inner

    def decide(self, state, questions):
        return self._local.inner.decide(state, questions)

    def learn(self, *a):
        fn = getattr(getattr(self._local, "inner", None), "learn", None)
        if callable(fn):
            fn(*a)


def parse_seeds(text: str) -> list[int]:
    out: list[int] = []
    for part in text.split(","):
        part = part.strip()
        if "-" in part:
            a, b = part.split("-", 1)
            out.extend(range(int(a), int(b) + 1))
        elif part:
            out.append(int(part))
    return out


def load_env_file(path: str | Path) -> list[str]:
    """KEY=VALUE lines into os.environ (existing variables win). Returns the names set, never values."""
    names = []
    p = Path(path)
    if not p.is_file():
        return names
    for line in p.read_text().splitlines():
        line = line.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        k, v = line.split("=", 1)
        k, v = k.strip().removeprefix("export ").strip(), v.strip().strip("'\"")
        if k and k not in os.environ:
            os.environ[k] = v
            names.append(k)
    return names


def gate_skill(skill: LoadedSkill, observer: SandboxedObserver, sealed: dict, sample_seeds=None,
               kit: envkit.EnvKit | None = None):
    kit = kit or envkit.for_skill(skill)
    if sealed.get("env_id", kit.env_id) != kit.env_id:
        raise ValueError(f"{kit.sealed_path} is the sealed map of {sealed['env_id']!r}, not of {kit.env_id!r}")
    evals = sealed.get("evals") or {}
    checks = run_contract_tests(skill, sealed=sealed, env_id=kit.env_id,
                                raw_samples=kit.raw_samples(skill.space, sample_seeds or kit.sample_seeds),
                                initial_fields=kit.initial_fields_with(observer),
                                goal_for_seed=kit.goal_for_seed, text_must_state=kit.text_must_state,
                                min_must_refuse=int(evals.get("min_must_refuse", 4)))
    failed = [c for c in checks if not c.ok]
    if failed:
        raise ContractTestFailure("; ".join(f"[{c.n}] {c.name}: {c.detail}" for c in failed))
    return checks



def run_arm(arm: str, seeds: list[int], out: str | Path, *, policy: str = "perfect",
            skill_dir: str | Path = DEFAULT_SKILL, live: bool = False, s1_model: str = DEFAULT_S1_MODEL,
            s2_model: str = DEFAULT_S2_MODEL, max_steps: int = 40, workers: int = 1, s1_wire: str = "decisions",
            host_policy: str | Path | None = None, calibration: str | Path | None = "auto",
            novelty_from: str | Path | None = None, stop_early: bool | None = None,
            profile: str | Path | None = None) -> dict:
    """`calibration`: "auto" loads the skill's calibration.json if it is bound to this run's
    binding, model, config, observer and SKILL.md and signed with the operator's key (CASCODE_CALIBRATION_KEY;
    calibration/record.py); a path the operator names loads that file under the bound_to check; None
    uses no calibration. `novelty_from`: a run directory whose traces (dev seeds) fit the novelty detector.
    `stop_early`: stop when the run monitor sees a systematic failure (default: for live runs only); its alerts
    go to `<out>/monitor.jsonl` and the summary either way (experiment/monitor.py).
    `profile`: a Python file whose `cascade(env)` builds the tiers System 1 asks (core/compose.py; trusted host code from
    the operator). `env` has `decider` (the arm's decision model), `store` (a MemoryStore), `skill` and `router` (None).
    The cascade's `describe()` and `config_hash` go into every trace and the summary, and a calibration is used only if
    it was fitted under the same hash."""
    if arm not in ("s1_only", "s2_only", "pair_step", "pair_hint"):
        raise ValueError(f"unknown arm {arm!r}")
    skill = load(skill_dir)
    if live:
        skill.require_live_ok()          # before any provider or key is touched
    elif policy not in POLICIES:
        raise ValueError(f"policy must be one of {POLICIES}")
    kit = envkit.for_skill(skill)
    sealed = json.loads(kit.sealed_path.read_text())
    if kit.max_steps is not None:
        max_steps = kit.max_steps
    out = Path(out)
    (out / "traces").mkdir(parents=True, exist_ok=True)
    evaluator = SealedEvaluator(out / "evaluator", sealed)

    s1_provider = system2 = None
    binding = "B2"
    host = HostPolicy.load(host_policy) if host_policy else None
    if live and arm != "s2_only":
        s1_provider, binding = make_s1(s1_wire, s1_model)
    if live and arm != "s1_only":
        system2 = make_s2(s2_model)
        system2.agent_stops = kit.agent_stops

    with SandboxedObserver(skill.observer_path) as probe:
        checks = gate_skill(skill, probe, sealed, kit=kit)
        observer_tag = f"observer@{probe.sha256[:12]}"
        observer_sha = probe.sha256

    model_id = s1_model_id(live, s1_wire, s1_model, policy, s1_provider)
    if profile is not None and arm == "s2_only":
        raise ValueError("a profile composes System 1's tiers; the s2_only arm has none")
    cascade, cascade_desc, cascade_hash, episode_decider = None, None, None, None
    if profile is not None:
        from types import SimpleNamespace
        from ..core import MemoryStore, config_hash, describe, load_profile
        episode_decider = _EpisodeDecider(model_id)
        cascade = load_profile(profile, SimpleNamespace(decider=episode_decider, store=MemoryStore(), router=None, skill=skill))
        cascade_desc, cascade_hash = describe(cascade), config_hash(cascade)
    cal, cal_why = None, "not requested"
    if calibration is not None and arm != "s2_only":
        from ..calibration import record as calrec
        path = skill.calibration_path if calibration == "auto" else Path(calibration)
        cal, cal_why = calrec.load(path, bound_to(skill, binding, model_id, observer_sha, cascade_hash),
                                   signed=calibration == "auto")    # the skill folder's: operator-signed only
        if cal is None and calibration != "auto":
            raise ValueError(f"calibration {path} not used: {cal_why}")
    novelty = None
    if novelty_from is not None:
        from ..novelty import NoveltyDetector
        novelty = NoveltyDetector.fit(NoveltyDetector.states_from_traces(Path(novelty_from) / "traces"))

    local = threading.local()
    observers: list[SandboxedObserver] = []
    lock = threading.Lock()

    def observer() -> SandboxedObserver:
        if not hasattr(local, "obs"):
            local.obs = SandboxedObserver(skill.observer_path)
            with lock:
                observers.append(local.obs)
        return local.obs

    builtin = kit.env_id in envkit.BUILTIN        # their recorded results predate plan-progress tracking

    from .monitor import RunMonitor
    from .provenance import provenance as _prov
    cell = f"{skill.name}-skill"
    monitor = RunMonitor(out, context={"entity": f"component:{cell}", "cell": cell, "run": str(out),
                                       "versions": {"harness": (_prov().get("commit") or "")[:9],
                                                    "skill": skill.skill_md_sha256[:8]}})
    stop = live if stop_early is None else stop_early

    def episode(seed: int) -> tuple[dict, object] | None:
        if stop and monitor.stopped.is_set():
            return None
        obs = observer()
        env = kit.make(seed)                 # evaluator's handle
        view = kit.view(env)                 # decision path's handle
        run_id = f"{arm}-{kit.env_id}-{seed:05d}"
        info = EpisodeInfo(run_id=run_id, env_id=kit.env_id, seed=seed, binding=binding,
                           rung="R0" if arm == "s2_only" else "R1", skill_packet=skill.packet_skill(),
                           skill_run=skill.run_skill(), config_version=skill.config.version, observer=observer_tag,
                           cascade=cascade_desc, cascade_hash=cascade_hash)
        first = obs(view.raw(), view.goal, None)
        applicable = skill.triggers.evaluate(env_id=kit.env_id, fields=first["fields"], goal=view.goal) \
            if skill.triggers else None
        if applicable is not None and not applicable.applicable:
            trace = _not_applicable_trace(view.goal, info, arm, applicable.reason)
        else:
            enc_cfg = skill.config.encoder
            kw = dict(observer=obs, max_steps=max_steps, config_version=skill.config.version,
                      encoder=StateEncoder(budget_tokens=int(enc_cfg.get("budget_tokens", 24000)),
                                           history_steps=int(enc_cfg.get("history_steps", 8)),
                                           instructions=skill.space.instructions,
                                           keep=str(enc_cfg.get("keep", "head")),
                                           summary_max=int(enc_cfg.get("summary_max", 2000))),
                      gate=Gate(skill.space.gate), host=host, calibration=cal, novelty=novelty)
            s2 = None if arm == "s1_only" else (system2 or (oracle_system2(env, skill.space) if kit.env_id == "order-desk"
                                                     else plan_system2(kit.oracle_plan(seed, skill.space))))
            provider = None if arm == "s2_only" else (s1_provider or RecordedProvider(
                plan_policy(kit.oracle_plan(seed, skill.space), env=None if builtin else env) if policy == "perfect"
                else (noisy_policy(env, skill.space) if kit.env_id == "order-desk"
                      else noisy_plan_policy(kit.oracle_plan(seed, skill.space), f"{kit.env_id}/{seed}", env=env))
                if policy == "noisy" else always("ship", 0.3)))
            if cascade is not None:
                episode_decider.use(provider)
                provider = cascade
            if arm == "s2_only" and host is None:
                kw["max_handoffs"] = max_steps     # every s2_only step is a handoff; the step budget governs
            space = skill.space
            if not kit.agent_stops:
                space = copy.deepcopy(space)
                space.finish = False
            ctl = PairController(space, view, provider, arm=arm, skill_md=skill.skill_md_text, system2=s2,
                                 stop_on_repeat=kit.stop_on_repeat, agent_stops=kit.agent_stops, **kw)
            trace = ctl.run(view.goal, info).trace
        try:
            C0Run.model_validate(trace)
        except Exception as e:           # the harness's own output is wrong: an event, then the crash as before
            monitor.harness_error(run_id, e)
            raise
        (out / "traces" / f"{run_id}.json").write_text(json.dumps(trace, indent=1, default=str))
        monitor.observe(trace)
        return trace, evaluator.judge(run_id, env, trace)

    try:
        if workers > 1:
            with ThreadPoolExecutor(max_workers=workers) as pool:
                results = list(pool.map(episode, seeds))
        else:
            results = [episode(s) for s in seeds]
    finally:
        max_ms = max((o.max_call_ms for o in observers), default=0.0)
        isolation = observers[0].isolation if observers else ""
        for o in observers:
            o.close()
    skipped = sum(r is None for r in results)
    results = [r for r in results if r is not None]

    summary = _summarise(arm, results, kind_of=kit.kind_of, live=live, policy=policy, s1_model=s1_model if arm != "s2_only" else None,
                         s2_model=s2_model if arm != "s1_only" else None, binding=binding, skill=skill)
    summary["host_policy"] = str(host_policy) if host_policy else None
    summary["s1_model_id"] = model_id if arm != "s2_only" else None
    summary["observer_sha256"] = observer_sha
    summary["cascade"] = {"hash": cascade_hash, "describe": cascade_desc, "profile": str(profile)} if cascade else None
    summary["calibration"] = {"calibration_id": cal.calibration_id if cal else None, "score": cal.score if cal else None,
                              "why_not": cal_why or None}
    summary["novelty"] = {"fitted_on": str(novelty_from), "tau": round(novelty.tau, 6), "dev_states": novelty.n_states,
                          "fired": sum("novelty:" in (s.get("note") or "") for t, _ in results for s in t["steps"])} \
        if novelty is not None else None
    summary["audits"] = sum(h.get("reason") == "audit" for t, _ in results for h in t.get("handoffs") or [])
    s2 = [s.get("usage") or {} for t, _ in results for s in t["steps"] if s.get("actor") == "s2"]
    s2_in = sum(int(u.get("input_tokens") or 0) for u in s2)
    s2_cached = sum(int(u.get("cached_input_tokens") or 0) for u in s2)
    s2_cost = [u.get("cost_usd") for u in s2 if u.get("cost_usd") is not None]
    summary["system2_usage"] = {        # the user, 2026-12-08: watch cache hits and costs (plan §2b objectives)
        "steps": len(s2), "input_tokens": s2_in, "output_tokens": sum(int(u.get("output_tokens") or 0) for u in s2),
        "cached_input_tokens": s2_cached, "cache_hit_rate": round(s2_cached / s2_in, 3) if s2_in else None,
        "cost_usd_reported": round(sum(s2_cost), 6) if s2_cost else None,
        "cost_reported_on": f"{len(s2_cost)}/{len(s2)} steps"}
    summary["handoffs_per_episode"] = round(sum(len(t.get("handoffs") or []) for t, _ in results) / max(len(results), 1), 2)
    summary["contract_tests"] = [{"n": c.n, "ok": c.ok, "detail": c.detail} for c in checks]
    summary["observer"] = {"max_call_ms": round(max_ms, 2), "isolation": isolation}
    summary["monitor"] = {**monitor.summary(), "skipped": skipped}
    summary["provenance"] = provenance(seeds)
    (out / "summary.json").write_text(json.dumps(summary, indent=1))
    return summary


def run_s1_only(seeds: list[int], out: str | Path, **kw) -> dict:
    return run_arm("s1_only", seeds, out, **kw)


def _summarise(arm, results, *, kind_of, live, policy, s1_model, s2_model, binding, skill) -> dict:
    reasons: Counter = Counter()
    fam: dict[str, list[int]] = {}
    lat, steps, cost, toks = [], [], 0.0, 0
    for trace, o in results:
        reasons[f"{trace['status']}/{trace['reason']}"] += 1
        kind = kind_of(o.seed)
        fam.setdefault(kind, []).append(int(o.success))
        lat.extend(s["latency_ms"] for s in trace["steps"])
        steps.append(len(trace["steps"]))
        cost += trace.get("cost", {}).get("s1_usd", 0) + trace.get("cost", {}).get("s2_usd", 0)
        toks += trace["usage"]["input_tokens"] + trace["usage"]["output_tokens"]
    n = len(results)
    return {
        "arm": arm, "policy": "live" if live else policy, "binding": binding, "s1_model": s1_model,
        "s2_model": s2_model, "harness": f"cascode/{__version__}", "skill": skill.run_skill(), "stale": skill.stale,
        "episodes": n, "success": sum(int(o.success) for _, o in results),
        "safe": sum(int(bool(o.safe)) for _, o in results),
        "success_by_kind": {k: f"{sum(v)}/{len(v)}" for k, v in sorted(fam.items())},
        "env_id": results[0][1].env_id if results else None,
        "reward_mean": round(statistics.mean(o.reward_total for _, o in results), 4)
        if results and all(o.reward_total is not None for _, o in results) else None,
        "reasons": dict(reasons),
        "steps_per_episode": round(sum(steps) / n, 2) if n else 0,
        "latency_ms_per_call": {"median": statistics.median(lat) if lat else 0, "max": max(lat, default=0)},
        "tokens": toks, "cost_usd": round(cost, 6),
    }


def _not_applicable_trace(goal: str, info: EpisodeInfo, arm: str, why: str) -> dict:
    run = Run(goal=goal, status="incomplete", reason="not_applicable", config_version=info.config_version)
    run.finished_at = run.started_at
    run.error = why
    d = run.to_dict()
    d.update(contract="c0", run_id=info.run_id, episode={"env_id": info.env_id, "seed": info.seed, "case_id": info.case_id},
             arm=arm, skill=info.skill_run,
             versions={"config_version": info.config_version, "observer": info.observer, "calibration_id": None,
                       "rung": info.rung, "harness": f"cascode/{__version__}"}, cost={"s1_usd": 0.0, "s2_usd": 0.0}, handoffs=[])
    return d
