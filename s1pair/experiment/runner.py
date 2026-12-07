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
from ..sandbox import SandboxedObserver
from ..skill.contract_tests import run_contract_tests
from ..skill.loader import LoadedSkill, load
from . import envkit
from .policies import always, noisy_policy, oracle_system2, plan_policy

REPO = Path(__file__).resolve().parents[2]
HOST_POLICY = REPO / "sealed" / "host-policy.yaml"
DEFAULT_SKILL = REPO / "skills" / "order-desk"
SEALED = REPO / "sealed" / "order-desk.actions.json"
POLICIES = ("perfect", "ship-0.3", "noisy")
DEFAULT_S1_MODEL = "perplexity/pplx-decider-v1.3:free"    # a decision model on OpenRouter's /api/alpha/decisions


class CostRecordingProvider:
    """Wraps an upstream decisions provider and keeps the `usage.cost` upstream drops (harness-spec §2)."""

    def __init__(self, inner):
        self.inner, self.model = inner, getattr(inner, "model", "")

    def decide(self, state, questions):
        d = self.inner.decide(state, questions)
        cost = ((d.raw or {}).get("usage") or {}).get("cost")
        d.usage = {**d.usage, "cost_usd": float(cost) if cost is not None else None}
        return d
DEFAULT_S2_MODEL = "nim/nvidia/nemotron-3.5-super-vl-120b-a12b"   # NVIDIA NIM: the testing endpoint (the owner, 2026-12-06)
NIM_CHAT = "https://integrate.api.nvidia.com/v1/chat/completions"


class ContractTestFailure(RuntimeError):
    pass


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
            novelty_from: str | Path | None = None) -> dict:
    """`calibration`: "auto" loads the skill's system1/calibration.json if it is bound to this run's
    binding, model, config, observer and SKILL.md; a path loads that file under the same check; None
    uses no calibration. `novelty_from`: a run directory whose traces (dev seeds) fit the novelty detector."""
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
    cal, cal_why = None, "not requested"
    if calibration is not None and arm != "s2_only":
        from ..calibration import record as calrec
        path = skill.dir / "system1" / "calibration.json" if calibration == "auto" else Path(calibration)
        cal, cal_why = calrec.load(path, bound_to(skill, binding, model_id, observer_sha))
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

    def episode(seed: int) -> tuple[dict, object]:
        obs = observer()
        env = kit.make(seed)                 # evaluator's handle
        view = kit.view(env)                 # decision path's handle
        run_id = f"{arm}-{kit.env_id}-{seed:05d}"
        info = EpisodeInfo(run_id=run_id, env_id=kit.env_id, seed=seed, binding=binding,
                           rung="R0" if arm == "s2_only" else "R1", skill_packet=skill.packet_skill(),
                           skill_run=skill.run_skill(), config_version=skill.config.version, observer=observer_tag)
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
                                           instructions=skill.space.instructions),
                      gate=Gate(skill.space.gate), host=host, calibration=cal, novelty=novelty)
            s2 = None if arm == "s1_only" else (system2 or (oracle_system2(env, skill.space) if kit.env_id == "order-desk"
                                                     else plan_system2(kit.oracle_plan(seed, skill.space))))
            provider = None if arm == "s2_only" else (s1_provider or RecordedProvider(
                plan_policy(kit.oracle_plan(seed, skill.space)) if policy == "perfect"
                else noisy_policy(env, skill.space) if policy == "noisy" else always("ship", 0.3)))
            if arm == "s2_only" and host is None:
                kw["max_handoffs"] = max_steps     # every s2_only step is a handoff; the step budget governs
            space = skill.space
            if not kit.agent_stops:
                space = copy.deepcopy(space)
                space.finish = False
            ctl = PairController(space, view, provider, arm=arm, skill_md=skill.skill_md_text, system2=s2,
                                 stop_on_repeat=kit.stop_on_repeat, agent_stops=kit.agent_stops, **kw)
            trace = ctl.run(view.goal, info).trace
        C0Run.model_validate(trace)
        (out / "traces" / f"{run_id}.json").write_text(json.dumps(trace, indent=1, default=str))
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

    summary = _summarise(arm, results, kind_of=kit.kind_of, live=live, policy=policy, s1_model=s1_model if arm != "s2_only" else None,
                         s2_model=s2_model if arm != "s1_only" else None, binding=binding, skill=skill)
    summary["host_policy"] = str(host_policy) if host_policy else None
    summary["s1_model_id"] = model_id if arm != "s2_only" else None
    summary["observer_sha256"] = observer_sha
    summary["calibration"] = {"calibration_id": cal.calibration_id if cal else None, "score": cal.score if cal else None,
                              "why_not": cal_why or None}
    summary["novelty"] = {"fitted_on": str(novelty_from), "tau": round(novelty.tau, 6), "dev_states": novelty.n_states,
                          "fired": sum("novelty:" in (s.get("note") or "") for t, _ in results for s in t["steps"])} \
        if novelty is not None else None
    summary["audits"] = sum(h.get("reason") == "audit" for t, _ in results for h in t.get("handoffs") or [])
    summary["handoffs_per_episode"] = round(sum(len(t.get("handoffs") or []) for t, _ in results) / max(len(results), 1), 2)
    summary["contract_tests"] = [{"n": c.n, "ok": c.ok, "detail": c.detail} for c in checks]
    summary["observer"] = {"max_call_ms": round(max_ms, 2), "isolation": isolation}
    (out / "summary.json").write_text(json.dumps(summary, indent=1))
    return summary


def make_s1(s1_wire: str, s1_model: str):
    """(provider, binding) for a live System 1: shared by `run_arm` and the decision service (`s1pair serve`)."""
    if s1_wire == "local":         # a local GGUF on llama-server, letter logprobs (B7); s1_model = server URL
        from ..bindings.local_logprob import LocalLogprobProvider
        url = s1_model if s1_model.startswith("http") else "http://127.0.0.1:8091"
        return LocalLogprobProvider(url, model=_served_model(url)), "B7"
    if s1_wire == "systemone":     # a local decision server (llama.cpp /v1/systemone, B1); s1_model = base URL
        from ..core import WireDecider as DecisionProvider
        from ..bindings.lazy import LazyQuestions
        from .. import gateway
        url = s1_model if s1_model.startswith("http") else "http://127.0.0.1:8092"
        if gateway.url() and not gateway.decider_model():
            raise ValueError("through a gateway the decision model cannot be discovered: set S1PAIR_DECIDER_MODEL "
                             "(the id the server reports, e.g. local/<gguf name>)")
        model = gateway.decider_model() or _served_model(url)
        return LazyQuestions(DecisionProvider(gateway.decider_base(url), "/v1/systemone", "none",
                                              model, headers=gateway.headers())), "B1"
    if s1_wire == "decisions":     # the Jev wire, any decision model OpenRouter serves on it
        return CostRecordingProvider(OpenRouterProvider(_key(), s1_model)), "B1"
    return ChatDecisionProvider(s1_model, _key()), "B6"      # a chat LLM prompted into the decision contract


def make_s2(s2_model: str):
    """A live System 2 by model prefix: `nim/` (NVIDIA NIM), `claude-code/`, else OpenRouter or a gateway."""
    if s2_model.startswith("claude-code/"):    # a Claude Code session on the user's plan (personal use)
        from ..s2.claude_code import ClaudeCodeSystem2
        return ClaudeCodeSystem2(s2_model.split("/", 1)[1])
    if s2_model.startswith("nim/"):            # NVIDIA NIM directly (build.nvidia.com), key NVIDIA_API_KEY
        from .. import gateway as _gw
        if _gw.url() or os.environ.get("S1PAIR_S2_GATEWAY_URL"):     # through the operator's gateway: its nim provider
            system2 = OpenRouterSystem2(s2_model, "via-gateway")
        else:
            key = os.environ.get("NVIDIA_API_KEY")
            if not key:
                raise ValueError("NVIDIA_API_KEY is not set: put it in .env and pass --env-file .env")
            system2 = OpenRouterSystem2(s2_model.split("/", 1)[1], key, url=NIM_CHAT)
        system2.model = s2_model
        return system2
    from .. import gateway as _gw
    return OpenRouterSystem2(s2_model, "via-gateway" if (_gw.url() or os.environ.get("S1PAIR_S2_GATEWAY_URL")) else _key())


def s1_model_id(live: bool, s1_wire: str, s1_model: str, policy: str, provider=None) -> str:
    """The System 1 model a calibration binds to: the recorded policy offline, else the configured or served id."""
    if not live:
        return f"recorded/{policy}"
    m = getattr(provider, "model", None) or getattr(getattr(provider, "inner", None), "model", None)
    return str(m or s1_model)


def bound_to(skill: LoadedSkill, binding: str, model: str, observer_sha256: str | None):
    from ..contracts.models import BoundTo
    return BoundTo(binding=binding, model=model, config_version=skill.config.version, config_sha256=skill.config_sha256,
                   observer_sha256=observer_sha256, skill_md_sha256=skill.skill_md_sha256)


def run_s1_only(seeds: list[int], out: str | Path, **kw) -> dict:
    return run_arm("s1_only", seeds, out, **kw)


def _served_model(url: str) -> str:
    import httpx
    try:
        data = httpx.get(f"{url}/v1/models", timeout=10).json().get("data") or []
        return "local/" + Path(str(data[0]["id"])).name if data else "local"
    except Exception:  # noqa: BLE001
        return "local"


def _key() -> str:
    key = os.environ.get("OPENROUTER_API_KEY")
    if not key:
        raise RuntimeError("OPENROUTER_API_KEY is not set (use --env-file)")
    return key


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
        "s2_model": s2_model, "harness": f"s1pair/{__version__}", "skill": skill.run_skill(), "stale": skill.stale,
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
                       "rung": info.rung, "harness": f"s1pair/{__version__}"}, cost={"s1_usd": 0.0, "s2_usd": 0.0}, handoffs=[])
    return d
