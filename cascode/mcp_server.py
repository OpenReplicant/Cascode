"""The harness as an MCP server: an agent that starts blank grows System 1 skills from a conversation.

    cascode mcp --skills DIR [--state DIR]        (stdio)

Any harness that speaks MCP (graphboard's agent, Claude Code, Substrate's assistant) can:
- `skills` / `skill`: see the skills it has, and one skill's actions, decisions, outcomes and calibration (read-only);
- `new_skill`: write a System 1 skill (SKILL.md and system1.yaml, the system1-skills standard) for a decision the conversation
  keeps needing: the choice, its options, how risky it is;
- `decide`: ask a skill for one decision. System 1 (the local decision model) answers when the calibrated gate allows,
  otherwise System 2 (NIM through the gateway). When neither may answer, the result says to ask the person: that is
  a normal outcome, not a failure. The harness decides and never acts;
- `record_outcome`: what was actually right (the person's answer). This is the feedback every fit learns from. It is
  recorded as `human` (the agent relays the person); the agent cannot claim `oracle`, `s2_audit` or `replay`, and an
  episode takes one outcome;
- `refit`: fit the skill's calibration from its outcomes, so System 1 takes over the decisions it is reliably right on.
  The minimum labels per risk level is the operator's (`Harness(min_labels=...)`, `--min-labels`), not the agent's. The
  record is signed with CASCODE_CALIBRATION_KEY when the server has it; without it the record is written but not used
  (calibration/record.py: an unsigned calibration.json in a skill folder is refused).

Read-only tools: skills, skill. `decide` writes a trace and calls models but changes nothing outside the harness's
state. new_skill, record_outcome and refit write.

Environment: the same as `cascode serve`. CASCODE_S1_MODEL (default http://127.0.0.1:8092, the decision server, or the
gateway when CASCODE_GATEWAY_URL and CASCODE_DECIDER_MODEL are set) and CASCODE_S2_MODEL (default NIM Nemotron VL; needs
NVIDIA_API_KEY, or the gateway). Labels and outcomes never reach a decision prompt.
"""
from __future__ import annotations

import functools
import json
import os
import re
import threading
from pathlib import Path


from .skill.scaffold import NAME, RISKS  # noqa: F401  (re-exported: the tools validate with them)
from .skill.scaffold import write_skill as _write_skill


REFIT_MIN_LABELS = 50          # labels per risk level before a refit fits a curve and a threshold (the operator's)
MCP_LABEL_SOURCE = "human"     # what the agent may record: the person's answer, relayed; never oracle/s2_audit/replay


class Harness:
    def __init__(self, skills: Path, state: Path, s1_model: str | None = None, s2_model: str | None = None,
                 s1_wire: str = "systemone", min_labels: int = REFIT_MIN_LABELS):
        self.skills, self.state = Path(skills), Path(state)
        self.min_labels = int(min_labels)
        self.skills.mkdir(parents=True, exist_ok=True)
        self.state.mkdir(parents=True, exist_ok=True)
        self.s1_model = s1_model or os.environ.get("CASCODE_S1_MODEL", "http://127.0.0.1:8092")
        self.s2_model = s2_model or os.environ.get("CASCODE_S2_MODEL", "")
        self.s1_wire = s1_wire
        self._svc: dict[str, object] = {}
        self._lock = threading.Lock()
        # The SDK runs sync tools on worker threads, so `refit` can swap a skill's service while a `decide` is using it.
        # The old one is closed when its last user lets go, not under it (its observer is a process the decision uses).
        self._users: dict[int, int] = {}          # id(service) -> tool calls holding it now
        self._retired: dict[int, object] = {}     # swapped out while held: closed by the last _release
        self._models = None

    def models(self):
        if self._models is None:
            from .models import DEFAULT_S2_MODEL, make_s1, make_s2, s1_model_id
            provider, binding = make_s1(self.s1_wire, self.s1_model)
            self._models = (provider, binding, make_s2(self.s2_model or DEFAULT_S2_MODEL),
                            s1_model_id(True, self.s1_wire, self.s1_model, "", provider))
        return self._models

    def service(self, name: str, fresh: bool = False, hold: bool = False):
        """The skill's service. With `hold`, the caller is using it until `_release(svc)`; a fresh one swapped in
        meanwhile leaves this one open until then."""
        from .serve import DecisionService
        if not NAME.match(name) or not (self.skills / name / "SKILL.md").is_file():
            raise ValueError(f"no skill {name!r} (see the skills tool)")
        with self._lock:
            if fresh or name not in self._svc:
                old = self._svc.pop(name, None)
                if old is not None:
                    if self._users.get(id(old)):
                        self._retired[id(old)] = old      # in use: the last user closes it
                    else:
                        old.close()
                provider, binding, s2, model_id = self.models()
                self._svc[name] = DecisionService(self.skills / name, self.state / name, provider=provider, system2=s2,
                                                  arm="pair_step" if s2 is not None else "s1_only",
                                                  binding=binding, model_id=model_id,
                                                  calibration="auto")
            svc = self._svc[name]
            if hold:
                self._users[id(svc)] = self._users.get(id(svc), 0) + 1
            return svc

    def _release(self, svc) -> None:
        with self._lock:
            left = self._users.get(id(svc), 1) - 1
            if left > 0:
                self._users[id(svc)] = left
                return
            self._users.pop(id(svc), None)
            retired = self._retired.pop(id(svc), None)
        if retired is not None:
            retired.close()

    # ---- tools
    def list_skills(self) -> list[dict]:
        out = []
        for d in sorted(p for p in self.skills.iterdir() if (p / "SKILL.md").is_file()):
            from .skill.loader import load
            try:
                s = load(d)
                out.append({"name": s.name, "description": s.frontmatter.get("description"),
                            "actions": sorted(s.space.actions), "outcomes": self._count(d.name, "decisions.jsonl"),
                            "decisions": self._count(d.name, "traces"),
                            "s1_share": self._s1_share(d.name),
                            "calibrated": s.calibration_path.is_file(),
                            "stale": bool(s.stale_reasons)})
            except Exception as exc:  # noqa: BLE001 - a broken skill is listed with its error, not hidden
                out.append({"name": d.name, "error": str(exc)[:300]})
        return out

    def _s1_share(self, name: str):
        """Share of this skill's decisions System 1 answered (None before any decision)."""
        rows = recent_decisions(self.state, name, 100)
        return round(sum(r["actor"] == "s1" for r in rows) / len(rows), 3) if rows else None

    def _count(self, name: str, what: str) -> int:
        p = self.state / name / what
        if what == "traces":
            return len(list(p.glob("*.json"))) if p.is_dir() else 0
        return sum(1 for line in open(p) if line.strip()) if p.is_file() else 0

    def show(self, name: str) -> dict:
        svc = self.service(name)
        rows = [json.loads(line) for line in open(self.state / name / "decisions.jsonl")] \
            if (self.state / name / "decisions.jsonl").is_file() else []
        right = sum(r["label"] != "wrong" for r in rows)
        return {**svc.health(), "instructions": svc.space.instructions,
                "actions": {k: {"risk": v.risk, "description": v.description} for k, v in svc.space.actions.items()},
                "decisions": self._count(name, "traces"), "outcomes": len(rows),
                "system1_right_on_outcomes": f"{right}/{len(rows)}" if rows else None,
                "recent": recent_decisions(self.state, name, 50)}

    def recent(self, name: str, limit: int = 10) -> list[dict]:
        """The latest decisions, newest first, so an agent in a new session can find the episode_id it needs to
        record an outcome (graphboard's demo, 2026-12-08: "those two decisions were right" had no way back)."""
        return recent_decisions(self.state, name, limit)

    def decide(self, name: str, situation: str, options: list[str] | None = None, fields: dict | None = None,
               episode_id: str = "", group: str = "") -> dict:
        svc = self.service(name, hold=True)
        req = {"raw": {"situation": situation, "options": options or [], "fields": fields or {}},
               "observation": {"text": situation, "fields": fields or {},
                               "candidates": {"options": {str(o): str(o) for o in options or []}}},
               "group": group or None}
        if episode_id:
            req["episode_id"] = episode_id
        try:
            r = svc.decide(req)
        finally:
            self._release(svc)
        if r["status"] == "held":
            r["next"] = ("Neither System 1 nor System 2 may decide this. Ask the person, then call record_outcome "
                         "with their answer: that is how the skill learns.")
        else:
            r["next"] = "Act on it if it fits. When you learn what was right, call record_outcome."
        return r

    def outcome(self, name: str, episode_id: str, action: str = "", choice: str = "", label: str = "",
                source: str = MCP_LABEL_SOURCE) -> dict:
        if source != MCP_LABEL_SOURCE:      # oracle, s2_audit and replay are the harness's own, never the agent's claim
            raise ValueError(f"record_outcome records the person's answer (source {MCP_LABEL_SOURCE!r}); "
                             f"{source!r} is not the agent's to claim")
        req = {"episode_id": episode_id, "label_source": source}
        if action:
            req["correct"] = {"action": action, "params": {"choice": choice} if choice else {}}
        else:
            req["label"] = label
        return self.service(name).outcome(req)

    def refit(self, name: str) -> dict:
        from .calibration import record
        from .models import bound_to
        svc = self.service(name)
        path = self.state / name / "decisions.jsonl"
        if not path.is_file():
            return {"refit": False, "why": "no outcomes yet: record some with record_outcome"}
        # the agent records only MCP_LABEL_SOURCE; lines from other sources (serve's outcome, an operator's import) are
        # skipped and counted, never mixed into this fit and never a reason to refuse it (analysis 4.2.8)
        rows, counts = record.decisions_from_file(path, source=MCP_LABEL_SOURCE)
        provider, binding, _, model_id = self.models()
        cal = record.build(rows, bound_to(svc.skill, binding, model_id, svc._observer.sha256),
                           source=counts["source"], min_labels=self.min_labels)
        out = record.write(cal, svc.skill.calibration_path)       # signed with the operator's key when it is set
        new = self.service(name, fresh=True)
        return {"refit": True, "out": str(out), "outcomes": counts, "calibration_id": cal.calibration_id,
                "in_use": new.cal is not None, "why_not_in_use": None if new.cal is not None else new.cal_why,
                "thresholds": {k: v.model_dump() for k, v in cal.thresholds.items()},
                "note": "a threshold of 1.01 means System 1 is not yet trusted at that risk level: more outcomes needed"}

    def close(self):
        for s in [*self._svc.values(), *self._retired.values()]:
            s.close()



def recent_decisions(state: Path, name: str, limit: int = 10) -> list[dict]:
    """A skill's latest decisions from its serve traces, newest first (also read by the prompt hook, cascode/hook.py)."""
    tdir = Path(state) / name / "traces"
    if not tdir.is_dir():
        return []
    dfile = Path(state) / name / "decisions.jsonl"
    labelled = {json.loads(line)["id"] for line in open(dfile) if line.strip()} if dfile.is_file() else set()
    out = []
    for p in sorted(tdir.glob("*.json"), key=lambda p: p.stat().st_mtime, reverse=True)[:max(1, min(limit, 100))]:
        t = json.loads(p.read_text())
        serve, steps = t.get("serve") or {}, t.get("steps") or []
        last = steps[-1] if steps else {}
        s1 = next((x for x in steps if x.get("actor") == "s1" and x.get("weakest") is not None), {})
        actor = last.get("actor")
        if t.get("status") == "incomplete":      # held: neither system decided, the person does
            actor = "person"
        out.append({"episode_id": serve.get("episode_id") or (t.get("episode") or {}).get("case_id") or t.get("run_id"),
                    "situation": (serve.get("situation") or "")[:300], "group": serve.get("group"),
                    "action": last.get("action"), "params": last.get("params") or {},
                    "actor": actor, "confidence": s1.get("weakest"), "threshold": s1.get("threshold"), "status": t.get("status"), "reason": t.get("reason"),
                    "at": serve.get("received_at"), "outcome_recorded": t.get("run_id") in labelled})
    return out

def decision_detail(state: Path, name: str, episode_id: str) -> dict:
    """One decision's path through the cascade, from its serve trace: each step (who acted, the verdict, the decider's
    probability per action, confidence against the needed level), the handoffs and why, and its cost, time, model and
    versions. Read only; what the person later said was right is not in it (only whether it is recorded)."""
    from .serve import check_episode_id
    episode_id = check_episode_id(str(episode_id))
    tdir = Path(state) / name / "traces"
    found = []
    for p in tdir.glob("serve-*.json") if tdir.is_dir() else []:
        if p.name.endswith(f"-{episode_id}.json"):
            t = json.loads(p.read_text())
            if (t.get("serve") or {}).get("episode_id") == episode_id:
                found.append(t)
    if len(found) != 1:
        raise ValueError(f"no decision recorded for episode_id {episode_id!r} in skill {name!r}")
    t = found[0]
    serve, versions = t.get("serve") or {}, t.get("versions") or {}
    dfile = Path(state) / name / "decisions.jsonl"
    recorded = dfile.is_file() and any(json.loads(line).get("id") == t.get("run_id") for line in open(dfile) if line.strip())
    steps = []
    for x in t.get("steps") or []:
        cal = {j.get("key"): j for j in x.get("judgments") or []}
        questions = []
        for k, a in (x.get("answers") or {}).items():
            q = (x.get("questions") or {}).get(k) or {}
            questions.append({"key": k, "choice": a.get("choice"), "probabilities": a.get("probabilities") or {},
                              "confidence": a.get("confidence"), "calibrated": (cal.get(k) or {}).get("calibrated"),
                              "meaning": q.get("criteria") or {}})
        steps.append({"actor": x.get("actor"), "verdict": x.get("verdict"), "action": x.get("action"),
                      "params": x.get("params") or {}, "confidence": x.get("weakest"), "threshold": x.get("threshold"),
                      "questions": questions, "latency_ms": x.get("latency_ms"), "usage": x.get("usage") or {},
                      "model": x.get("served_model"), "note": x.get("note") or None,
                      "result": ((x.get("result") or {}).get("text") or "")[:300]})
    return {"episode_id": episode_id, "skill": name, "situation": serve.get("situation"), "group": serve.get("group"),
            "at": serve.get("received_at"), "status": t.get("status"), "reason": t.get("reason"),
            "error": t.get("error"), "summary": t.get("summary"), "arm": t.get("arm"), "steps": steps,
            "handoffs": [{"step": h.get("step"), "reason": h.get("reason"), "response_mode": h.get("response_mode")}
                         for h in t.get("handoffs") or []],
            "seconds": round(t["finished_at"] - t["started_at"], 3) if t.get("finished_at") and t.get("started_at") else None,
            "cost_usd": t.get("cost") or {}, "usage": t.get("usage") or {},
            "versions": {"calibration_id": versions.get("calibration_id"), "observer": versions.get("observer"),
                         "config_version": versions.get("config_version"), "harness": versions.get("harness"),
                         "skill_md_sha256": (t.get("skill") or {}).get("skill_md_sha256")},
            "outcome_recorded": bool(recorded)}


SKILLS_VIEW = "ui://cascode/skills"
_SECRET = re.compile(r"(?i)\b(?:nvapi-|sk-|ghp_|xox[bp]-)[A-Za-z0-9_\-]{8,}|bearer\s+[A-Za-z0-9._\-]{8,}"
                     r"|((?:api[_-]?key|token|secret|password)\s*[=:]\s*)\S+")


def error_text(exc: BaseException) -> str:
    """The cause's message for the client: one short line, no traceback, secret-looking values removed."""
    msg = " ".join(str(exc).split()) or type(exc).__name__
    msg = _SECRET.sub(lambda m: (m.group(1) or "") + "[redacted]", msg)
    return f"{type(exc).__name__}: {msg[:400]}"


def _safe(fn):
    """Tool errors carry the cause's message (the stock wrapper says only "Error executing tool X")."""
    from mcp.server.mcpserver.exceptions import ToolError

    @functools.wraps(fn)
    def run(*a, **kw):
        try:
            return fn(*a, **kw)
        except ToolError:
            raise
        except Exception as exc:  # noqa: BLE001
            raise ToolError(error_text(exc)) from exc
    return run


def build_server(h: Harness):
    from mcp.server import MCPServer
    from mcp.server.apps import Apps, ResourceCsp
    apps = Apps()
    html = (Path(__file__).parent / "views" / "skills.html").read_text(encoding="utf-8")
    apps.add_html_resource(SKILLS_VIEW, html, name="skills", title="Skills",
                           description="The skills, and per skill its recent decisions and call rate.",
                           csp=ResourceCsp(connect_domains=[]))

    def j(x) -> str:
        return json.dumps(x, indent=1, default=str)

    @apps.tool(resource_uri=SKILLS_VIEW, annotations={"readOnlyHint": True})
    @_safe
    def skills() -> str:
        """The System 1 skills this agent has grown: each one's actions, decisions made, outcomes recorded, whether
        it is calibrated. Read-only. Start here."""
        return j(h.list_skills())

    @apps.tool(resource_uri=SKILLS_VIEW, annotations={"readOnlyHint": True})
    @_safe
    def skill(name: str) -> str:
        """One skill in detail: instructions, actions and risks, how often System 1 was right on recorded outcomes,
        calibration. Read-only."""
        return j(h.show(name))

    @apps.tool(resource_uri=SKILLS_VIEW, annotations={"readOnlyHint": True})
    @_safe
    def decision(skill: str, episode_id: str) -> str:
        """One decision in detail (episode_id from recent_decisions): each step through the cascade, who acted and
        why it was handed on, the decider's probability per action against the needed confidence, time, tokens,
        cost and the versions it ran with. Read-only."""
        return j(decision_detail(h.state, skill, episode_id))

    mcp = MCPServer("cascode", extensions=[apps])
    _tool = mcp.tool

    def tool(**kw):
        return lambda fn: _tool(**kw)(_safe(fn))

    @tool()
    def new_skill(name: str, description: str, instructions: str, actions: list[dict], when_to_use: str = "",
                  source: str = "") -> str:
        """Write a new System 1 skill for a decision that keeps coming up. name: lowercase-hyphenated.
        description: what it decides and when to use it. instructions: how to decide, in plain words (the one text the decider reads; it is
        stored once, as x-cascode.instructions in system1.yaml). actions: [{name: snake_case, description, risk: read|write|destructive, options?: true, choose?: "..."}];
        an action with options: true takes one of the options passed to `decide` (as its `choice`); `choose` is the
        question the decider is asked for that choice, the only other text it reads.
        source: where the need came from (a map item id or a note path), kept in SKILL.md's frontmatter."""
        return j({"created": str(_write_skill(h.skills, name, description, instructions, actions, when_to_use, source))})

    @tool()
    def decide(skill: str, situation: str, options: list[str] | None = None, fields: dict | None = None,
               episode_id: str = "", group: str = "") -> str:
        """Ask a skill for one decision. situation: what is known now, in plain text. options: the choices, when the
        action picks one. Returns who decided (s1 = the fast local model, s2 = the larger model), the action, its
        confidence, and `held` when a person should decide. Decides only; you act."""
        return j(h.decide(skill, situation, options, fields, episode_id, group))

    @tool()
    def recent_decisions(skill: str, limit: int = 10) -> str:
        """The skill's latest decisions, newest first: episode_id, situation, action and params, who decided, and
        whether an outcome is already recorded. Use it to find the episode_id for record_outcome. Read-only."""
        return j(h.recent(skill, limit))

    @tool()
    def record_outcome(skill: str, episode_id: str, action: str = "", choice: str = "", label: str = "") -> str:
        """Record what the person said was right for a decision (episode_id from `decide`): the correct action and
        choice, or a label optimal | acceptable | wrong. One outcome per episode."""
        return j(h.outcome(skill, episode_id, action, choice, label))

    @tool()
    def refit(skill: str) -> str:
        """Fit the skill's calibration from its recorded outcomes, so System 1 takes the decisions it is reliably
        right on and hands over the rest."""
        return j(h.refit(skill))

    return mcp


def parse_http(spec: str) -> tuple[str, int]:
    """`HOST:PORT` or a bare `PORT` (then 127.0.0.1) to (host, port)."""
    host, _, port = spec.rpartition(":")
    if not port.isdigit() or not 0 < int(port) < 65536:
        raise ValueError(f"--http wants HOST:PORT or PORT, not {spec!r}")
    return host or "127.0.0.1", int(port)


def main(argv: list[str] | None = None) -> int:
    import argparse
    ap = argparse.ArgumentParser(prog="cascode mcp")
    ap.add_argument("--skills", required=True, help="folder of skills (each a folder with SKILL.md and system1.yaml)")
    ap.add_argument("--state", default=None, help="traces and outcomes; default <skills>/../.cascode")
    ap.add_argument("--s1-model", default=None)
    ap.add_argument("--s2-model", default=None)
    ap.add_argument("--min-labels", type=int, default=REFIT_MIN_LABELS,
                    help="labels per risk level before refit trusts System 1 there (the operator's, not the agent's)")
    ap.add_argument("--http", metavar="HOST:PORT", default=None,
                    help="serve MCP's Streamable HTTP at /mcp instead of stdio (a bare PORT binds 127.0.0.1). "
                         "No authentication here: put a reverse proxy that owns it in front.")
    a = ap.parse_args(argv)
    http = parse_http(a.http) if a.http else None
    skills = Path(a.skills)
    h = Harness(skills, Path(a.state) if a.state else skills.parent / ".cascode", a.s1_model, a.s2_model,
                min_labels=a.min_labels)
    try:
        if http:
            build_server(h).run("streamable-http", host=http[0], port=http[1])
        else:
            build_server(h).run()
    finally:
        h.close()
    return 0
