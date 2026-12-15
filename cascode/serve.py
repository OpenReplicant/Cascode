"""The harness as a service (plan §7c, integration milestone I1): one calibrated decision per request.

    cascode serve --skill skills/doclabel --arm pair_step --s1-wire systemone --s1-model http://127.0.0.1:8092 \
        --s2-model nim/nvidia/nemotron-3.5-super-vl-120b-a12b --calibration auto --out runs/serve --port 8095

The harness **decides and never acts.** Each request becomes a one-step environment: it shows System 1 the
observation it was given, and `execute` only records the chosen action. The caller (Substrate's actuator queue)
executes it, or puts it before a person when the gate says so.

    POST /v1/s1/decide   {"episode_id"?, "goal"?, "group"?, "situation"?, and either
                          "span": {doc_id, line_no, line, start, end, previous_line?, proposed?}   (doclabel), or
                          "raw": {...}, "observation": {"text", "fields", "candidates"}            (any skill)}
        -> {"episode_id", "status": "decided" | "held", "actor": "s1" | "s2" | null, "action", "params", "risk",
            "confidence", "threshold", "reason", "handoff" (c0 HandoffPacket when held), "calibration_id", "run_id"}

    POST /v1/s1/outcome  {"episode_id", "feedback": accept|reject|rephrase..., "label_source": "human" | "s2_audit" | "oracle" | "replay",
                          and either "correct": {"action", "params"} or "label": "optimal" | "acceptable" | "wrong"}
        -> the labelled-decision line written to <out>/decisions.jsonl (s1-specs/doclabel-format.md §1), the input
           of `cascode calibrate --decisions`. It labels **System 1's own answer**, held or not, so the next fit learns
           where System 1 is right. One outcome per decision: a second one for the same episode is refused (400).

    GET /health          {"ok", "skill", "arm", "binding", "model", "calibration_id", "decided", "held"}

Every request's trace is written to <out>/traces/<run_id>.json (c0 Run). Reward, gold and labels never reach a
decision state: an outcome is only ever read back from the decisions file, by the fit.
"""
from __future__ import annotations

import copy
import json
import threading
import time
import uuid
from pathlib import Path

from .calibration import feedback
from .contracts.models import Run as C0Run
from .core import Gate, StateEncoder
from .core.env import Environment, Observation, Result
from .loop.controller import EpisodeInfo, PairController
from .sandbox import SandboxedObserver
from .skill.loader import load

LABELS = ("optimal", "acceptable", "wrong")
SOURCES = ("human", "s2_audit", "oracle", "replay")


# Request formats from the edge: request key -> "module:function(value, cache) -> (Observation, raw, goal, env_id)".
# The core never imports an environment; an adapter is loaded by name when a request uses its key.
REQUEST_ADAPTERS = {"span": "cascode.envs.doclabel:request_parts"}


class RequestError(ValueError):
    """The request is malformed: 400, nothing decided."""


def check_episode_id(episode_id: str) -> str:
    if not episode_id or not all(c.isalnum() or c in "-_." for c in episode_id) or len(episode_id) > 80:
        raise RequestError("episode_id: letters, digits, - _ . only, at most 80")
    return episode_id


class RequestEnv(Environment):
    """One request as an environment: the given observation, and an `execute` that records instead of acting."""

    def __init__(self, observation: Observation, raw: dict, goal: str, env_id: str):
        self._obs, self._raw, self.goal, self.env_id = observation, raw, goal, env_id
        self.decided: tuple[str, dict] | None = None

    def observe(self) -> Observation:
        o = copy.deepcopy(self._obs)
        o.terminal = self.decided is not None
        return o

    def execute(self, action: str, params: dict) -> Result:
        if self.decided is not None:
            return Result(ok=False, text="Already decided.", terminal=True)
        self.decided = (action, dict(params or {}))
        return Result(ok=True, text=f"Decided (the caller acts): {action} {json.dumps(params, sort_keys=True)}",
                      fields={"decided": action}, terminal=True)

    def raw(self) -> dict:
        return copy.deepcopy(self._raw)


class DecisionService:
    def __init__(self, skill_dir: str | Path, out: str | Path, *, provider, system2=None, arm: str = "s1_only",
                 binding: str = "B1", model_id: str = "", calibration: str | Path | None = "auto", host=None):
        if arm not in ("s1_only", "pair_step"):
            raise ValueError("the service runs s1_only or pair_step")
        self.skill = load(skill_dir)
        self.arm, self.binding, self.model_id, self.host = arm, binding, model_id, host
        self.provider, self.system2 = provider, system2
        if system2 is not None:
            system2.agent_stops = False
        self.out = Path(out)
        (self.out / "traces").mkdir(parents=True, exist_ok=True)
        self.space = copy.deepcopy(self.skill.space)
        self.space.finish = False                 # one decision per request: there is nothing to finish
        envs = (self.skill.manifest or {}).get("environments") or []       # the skill names its environment
        self.env_id = str(envs[0].get("id")) if envs and envs[0].get("id") else self.skill.dir.name
        self._observer = SandboxedObserver(self.skill.observer_path)
        self._lock = threading.Lock()             # one decision at a time: the observer and the decider are serial
        self.cal, self.cal_why = None, "not requested"
        if calibration is not None:
            from .calibration import record as calrec
            from .models import bound_to
            path = self.skill.calibration_path if calibration == "auto" else Path(calibration)
            self.cal, self.cal_why = calrec.load(path, bound_to(self.skill, binding, model_id, self._observer.sha256),
                                                 signed=calibration == "auto")   # the skill folder's: operator-signed only
            if self.cal is None and calibration != "auto":
                raise ValueError(f"calibration {path} not used: {self.cal_why}")
        self._cache: dict = {}                      # request adapters keep their parsed setup here (e.g. an ontology)
        self.counts = {"decided": 0, "held": 0}

    def close(self) -> None:
        self._observer.close()

    # ---------------------------------------------------------------------------------------------- decide
    def _env_for(self, req: dict) -> RequestEnv:
        goal = str(req.get("goal") or "")
        for key, ref in REQUEST_ADAPTERS.items():  # an edge format (e.g. doclabel's "span"), loaded by name
            if key in req:
                import importlib
                mod, fn = ref.split(":")
                try:
                    obs, raw, adapter_goal, env_id = getattr(importlib.import_module(mod), fn)(req[key], self._cache)
                except ValueError as exc:
                    raise RequestError(str(exc)) from exc
                return RequestEnv(obs, raw, goal or adapter_goal, env_id)
        if not isinstance(req.get("raw"), dict):
            raise RequestError('a request needs "span", or a "raw" object (what the skill\'s observer reads)')
        if req.get("observation") is not None and not isinstance(req["observation"], dict):
            raise RequestError('"observation", when given, is an object')
        o = req.get("observation") or {}            # optional: the skill's observer builds the state from raw
        obs = Observation(text=str(o.get("text") or ""), fields=dict(o.get("fields") or {}),
                          candidates=dict(o.get("candidates") or {}))
        return RequestEnv(obs, req["raw"], goal, str(req.get("env_id") or self.env_id))

    def decide(self, req: dict) -> dict:
        episode_id = check_episode_id(str(req.get("episode_id") or uuid.uuid4().hex[:16]))
        env = self._env_for(req)
        run_id = f"serve-{env.env_id}-{episode_id}"
        enc = self.skill.config.encoder
        info = EpisodeInfo(run_id=run_id, env_id=env.env_id, case_id=episode_id, binding=self.binding, rung="R1",
                           skill_packet=self.skill.packet_skill(), skill_run=self.skill.run_skill(),
                           config_version=self.skill.config.version,
                           observer=f"observer@{self._observer.sha256[:12]}")
        with self._lock:
            ctl = PairController(self.space, env, self.provider, arm=self.arm, skill_md=self.skill.skill_md_text,
                                 system2=self.system2, observer=self._observer, max_steps=2, refusal_streak=1,
                                 max_handoffs=1, config_version=self.skill.config.version,
                                 encoder=StateEncoder(budget_tokens=int(enc.get("budget_tokens", 24000)),
                                                      history_steps=int(enc.get("history_steps", 8)),
                                                      instructions=self.space.instructions),
                                 gate=Gate(self.space.gate), host=self.host, calibration=self.cal,
                                 stop_on_repeat=False, agent_stops=False)
            trace = ctl.run(env.goal, info).trace
        situation = req.get("situation") or (req.get("raw") or {}).get("situation")
        trace["serve"] = {"episode_id": episode_id, "group": req.get("group"), "situation": situation,
                          "received_at": time.time()}
        C0Run.model_validate({k: v for k, v in trace.items() if k != "serve"})
        (self.out / "traces" / f"{run_id}.json").write_text(json.dumps(trace, indent=1, default=str))
        s1 = next((s for s in trace["steps"] if s.get("actor") == "s1"), None)
        decided = env.decided
        actor = None
        if decided is not None:
            last = trace["steps"][-1]
            actor = last.get("actor")
        action, params = decided if decided else ((s1 or {}).get("action"), (s1 or {}).get("params") or {})
        act = self.space.actions.get(action) if action else None
        self.counts["decided" if decided else "held"] += 1
        # the decider's own probabilities over the actions (before any calibration offset): a caller that labels
        # decisions itself, rather than through /v1/s1/outcome, needs them to fit the offsets
        na = ((s1 or {}).get("answers") or {}).get("next_action") or {}
        return {"episode_id": episode_id, "run_id": run_id, "status": "decided" if decided else "held",
                "actor": actor, "action": action, "params": params, "risk": act.risk if act else None,
                "confidence": (s1 or {}).get("weakest"), "threshold": (s1 or {}).get("threshold"),
                "probabilities": na.get("probabilities"),
                "reason": trace.get("reason"), "handoff": trace.get("handoff"),
                "calibration_id": self.cal.calibration_id if self.cal else None}

    # ---------------------------------------------------------------------------------------------- outcome
    def outcome(self, req: dict) -> dict:
        episode_id = check_episode_id(str(req.get("episode_id") or ""))
        src = req.get("label_source")
        if src not in SOURCES:
            raise RequestError(f"label_source must be one of {SOURCES}")
        trace = self._trace_of(episode_id)
        s1 = next((s for s in trace["steps"] if s.get("actor") == "s1" and s.get("weakest") is not None), None)
        if s1 is None:
            raise RequestError("System 1 gave no scored answer in this episode: nothing to label")
        if "feedback" in req:             # a person's reaction (calibration/feedback.py): a rephrase judges nothing
            try:
                label = feedback.label_for(req["feedback"])
            except ValueError as exc:
                raise RequestError(str(exc))
            if label is None:
                raise RequestError(f"feedback {req['feedback']!r} judges nothing: no label written")
        elif "correct" in req:
            c = req["correct"] or {}
            label = "optimal" if (c.get("action") == s1["action"] and (c.get("params") or {}) == (s1.get("params") or {})) \
                else "wrong"
        else:
            label = req.get("label")
            if label not in LABELS:
                raise RequestError(f'give "correct": {{action, params}}, or "label" in {LABELS}')
        act = self.space.actions.get(s1["action"])
        serve = trace.get("serve") or {}
        na = (s1.get("answers") or {}).get("next_action") or {}
        line = {"id": trace["run_id"], "risk": act.risk if act else "write", "label": label, "label_source": src,
                "scores": {"confidence": s1["weakest"],
                           **({"probabilities": na["probabilities"]} if na.get("probabilities") else {})},
                "correct": (req.get("correct") or {}).get("action") if "correct" in req else None,
                "risks": {k: a.risk for k, a in self.space.actions.items()}, "group": serve.get("group") or trace["run_id"],
                "situation": serve.get("situation"), "split": "train",
                "s1_answer": {"action": s1["action"], "params": s1.get("params") or {}},
                "calibration_id": (trace.get("versions") or {}).get("calibration_id")}
        with self._lock:
            if trace["run_id"] in self.labelled():     # one label per decision: a repeat would weigh the fit
                raise RequestError(f"an outcome is already recorded for episode_id {episode_id!r}")
            with open(self.out / "decisions.jsonl", "a") as f:
                f.write(json.dumps(line) + "\n")
        return line

    def _trace_of(self, episode_id: str) -> dict:
        """The one trace whose recorded episode id is exactly `episode_id` (no pattern built from the caller's text)."""
        found = []
        for p in (self.out / "traces").glob("serve-*.json"):
            if not p.name.endswith(f"-{episode_id}.json"):
                continue
            t = json.loads(p.read_text())
            if (t.get("serve") or {}).get("episode_id") == episode_id:
                found.append(t)
        if len(found) != 1:
            raise RequestError(f"no decision recorded for episode_id {episode_id!r}")
        return found[0]

    def labelled(self) -> set[str]:
        """run_ids that already have an outcome in decisions.jsonl."""
        p = self.out / "decisions.jsonl"
        return {json.loads(x)["id"] for x in p.read_text().splitlines() if x.strip()} if p.is_file() else set()

    def health(self) -> dict:
        return {"ok": True, "skill": self.skill.dir.name, "arm": self.arm, "binding": self.binding,
                "model": self.model_id, "calibration_id": self.cal.calibration_id if self.cal else None,
                "calibration_why_not": None if self.cal else self.cal_why, **self.counts}


TOKEN_ENV = "CASCODE_SERVE_TOKEN"


def is_loopback(host: str) -> bool:
    """True for an address only this machine can reach (127.0.0.0/8, ::1, localhost)."""
    import ipaddress
    if host == "localhost":
        return True
    try:
        return ipaddress.ip_address(host.strip("[]")).is_loopback
    except ValueError:
        return False


def check_bind(host: str, token: str | None) -> None:
    """Refuse to serve off loopback without a token (2026-12-12: `--host 0.0.0.0` opened decide and outcome to anyone
    who could reach the port, and outcome labels the decisions the next fit learns from)."""
    if not token and not is_loopback(host):
        raise ValueError(f"refusing to serve on {host} without a token: set {TOKEN_ENV} (callers then send "
                         f"Authorization: Bearer <token>), or bind 127.0.0.1")


def app(service: DecisionService, token: str | None = None):
    """A Starlette app over the service. Malformed requests get 400; nothing else is caught.

    With `token`, /v1/* needs `Authorization: Bearer <token>` (401 otherwise); /health stays open and says nothing
    secret. `decide` and `outcome` are synchronous (a decision can take seconds), so they run in a worker thread and
    the event loop keeps answering /health; the service's own lock still takes one decision at a time."""
    import hmac
    from starlette.applications import Starlette
    from starlette.concurrency import run_in_threadpool
    from starlette.responses import JSONResponse
    from starlette.routing import Route
    want = f"Bearer {token}".encode() if token else None

    def _authorised(request) -> bool:
        return want is None or hmac.compare_digest(request.headers.get("authorization", "").encode(), want)

    async def _body(request):
        try:
            b = await request.json()
        except ValueError:
            raise RequestError("the body is not JSON") from None
        if not isinstance(b, dict):
            raise RequestError("the body must be a JSON object")
        return b

    def _route(fn):
        async def handler(request):
            if not _authorised(request):
                return JSONResponse({"error": "unauthorised"}, status_code=401,
                                    headers={"www-authenticate": "Bearer"})
            try:
                return JSONResponse(await run_in_threadpool(fn, await _body(request)))
            except RequestError as exc:
                return JSONResponse({"error": str(exc)}, status_code=400)
        return handler

    async def health(_request):
        return JSONResponse(service.health())

    return Starlette(routes=[Route("/v1/s1/decide", _route(service.decide), methods=["POST"]),
                             Route("/v1/s1/outcome", _route(service.outcome), methods=["POST"]),
                             Route("/health", health, methods=["GET"])])
