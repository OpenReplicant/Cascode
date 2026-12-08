"""The harness as an MCP server: an agent that starts blank grows System 1 skills from a conversation.

    s1pair mcp --skills DIR [--state DIR]        (stdio)

Any harness that speaks MCP (graphboard's agent, Claude Code, Substrate's assistant) can:
- `skills` / `skill`: see the skills it has, and one skill's actions, decisions, outcomes and calibration (read-only);
- `new_skill`: write a System 1 skill (SKILL.md and system1/, the skills standard) for a decision the conversation
  keeps needing: the choice, its options, how risky it is;
- `decide`: ask a skill for one decision. System 1 (the local decision model) answers when the calibrated gate allows,
  otherwise System 2 (NIM through the gateway). When neither may answer, the result says to ask the person: that is
  a normal outcome, not a failure. The harness decides and never acts;
- `record_outcome`: what was actually right (the person's answer, or a later check). This is the feedback every fit
  learns from;
- `refit`: fit the skill's calibration from its outcomes, so System 1 takes over the decisions it is reliably right on.

Read-only tools: skills, skill. `decide` writes a trace and calls models but changes nothing outside the harness's
state. new_skill, record_outcome and refit write.

Environment: the same as `s1pair serve`. S1PAIR_S1_MODEL (default http://127.0.0.1:8092, the decision server, or the
gateway when S1PAIR_GATEWAY_URL and S1PAIR_DECIDER_MODEL are set) and S1PAIR_S2_MODEL (default NIM Nemotron VL; needs
NVIDIA_API_KEY, or the gateway). Labels and outcomes never reach a decision prompt.
"""
from __future__ import annotations

import json
import os
import re
import threading
from pathlib import Path

import yaml

NAME = re.compile(r"^[a-z0-9]+(-[a-z0-9]+)*$")
RISKS = ("read", "write", "destructive")

OBSERVER = '''"""Observer written by s1pair new_skill: the situation as given, its fields, and the options to choose from.

Pure function: standard library only, no I/O, no clock, no randomness.
"""


def observe(raw, goal, prev):
    fields = dict(raw.get("fields") or {})
    text = str(raw.get("situation") or "")
    if fields:
        text += "\\n" + "\\n".join(f"{k}: {v}" for k, v in sorted(fields.items()))
    return {
        "text": text,
        "fields": fields,
        "candidates": {"options": {str(o): str(o) for o in raw.get("options") or []}},
        "terminal": False,
        "artifacts": [],
        "realtime": False,
    }
'''


def _write_skill(root: Path, name: str, description: str, instructions: str, actions: list[dict],
                 when_to_use: str = "", source: str = "") -> Path:
    if not NAME.match(name) or len(name) > 64:
        raise ValueError("name: lowercase letters, digits and single hyphens, at most 64 characters")
    if not description.strip() or len(description) > 1024:
        raise ValueError("description: one to 1024 characters")
    if not actions:
        raise ValueError("a skill needs at least one action")
    d = root / name
    if d.exists():
        raise ValueError(f"skill {name!r} already exists")
    cfg_actions, rows, risk = {}, [], {}
    for a in actions:
        an = str(a.get("name") or "")
        if not re.match(r"^[a-z][a-z0-9_]{0,40}$", an):
            raise ValueError(f"action name {an!r}: lowercase snake_case")
        r = a.get("risk", "write")
        if r not in RISKS:
            raise ValueError(f"action {an}: risk is one of {RISKS}")
        entry = {"description": str(a.get("description") or an), "risk": r}
        opts = a.get("options")
        if opts:
            entry["params"] = {"choice": {"from": "options",
                                          "instructions": str(a.get("choose") or "Which option fits this situation?")}}
        cfg_actions[an] = entry
        risk[an] = r
        rows.append(f"| `{an}{'(choice)' if opts else ''}` | {r} | {entry['description']} |")
    (d / "system1").mkdir(parents=True)
    front = {"name": name, "description": description.strip(), "license": "Apache-2.0",
             "metadata": {"system1-spec": "0-draft", "system1-manifest": "system1/manifest.yaml",
                          "author": "llm (from a conversation)",
                          **({"source": source.strip()[:300]} if source.strip() else {})}}
    (d / "SKILL.md").write_text("---\n" + yaml.safe_dump(front, sort_keys=False, width=110) + "---\n\n"
                                f"# {name}\n\n{instructions.strip()}\n\n"
                                + (f"## When to use\n\n{when_to_use.strip()}\n\n" if when_to_use.strip() else "")
                                + "## Actions\n\n| Action | Risk | What it does |\n|---|---|---|\n" + "\n".join(rows)
                                + "\n\nWhen unsure, hand the decision over: System 2 decides, or a person.\n")
    cfg = {"version": 1, "instructions": instructions.strip(),
           "gate": {"read": 0.5, "write": 0.7, "destructive": 0.9, "finish": 0.5},
           "encoder": {"history_steps": 0, "budget_tokens": 4000}, "escalate": True, "actions": cfg_actions}
    (d / "system1" / "config.yaml").write_text(f"# Written by s1pair new_skill from a conversation.\n"
                                               + yaml.safe_dump(cfg, sort_keys=False, width=110))
    (d / "system1" / "observer.py").write_text(OBSERVER)
    from .skill.loader import write_manifest
    write_manifest(d, authors={"config.yaml": "llm", "observer.py": "llm"},
                   environments=[{"id": "request", "kind": "harness-builtin", "ref": "s1pair.serve.RequestEnv"}],
                   risk=risk, decision={"question_types": ["choice", "noul"], "bindings_tested": []})
    return d


class Harness:
    def __init__(self, skills: Path, state: Path, s1_model: str | None = None, s2_model: str | None = None,
                 s1_wire: str = "systemone"):
        self.skills, self.state = Path(skills), Path(state)
        self.skills.mkdir(parents=True, exist_ok=True)
        self.state.mkdir(parents=True, exist_ok=True)
        self.s1_model = s1_model or os.environ.get("S1PAIR_S1_MODEL", "http://127.0.0.1:8092")
        self.s2_model = s2_model or os.environ.get("S1PAIR_S2_MODEL", "")
        self.s1_wire = s1_wire
        self._svc: dict[str, object] = {}
        self._lock = threading.Lock()
        self._models = None

    def models(self):
        if self._models is None:
            from .models import DEFAULT_S2_MODEL, make_s1, make_s2, s1_model_id
            provider, binding = make_s1(self.s1_wire, self.s1_model)
            self._models = (provider, binding, make_s2(self.s2_model or DEFAULT_S2_MODEL),
                            s1_model_id(True, self.s1_wire, self.s1_model, "", provider))
        return self._models

    def service(self, name: str, fresh: bool = False):
        from .serve import DecisionService
        if not NAME.match(name) or not (self.skills / name / "SKILL.md").is_file():
            raise ValueError(f"no skill {name!r} (see the skills tool)")
        with self._lock:
            if fresh or name not in self._svc:
                old = self._svc.pop(name, None)
                if old is not None:
                    old.close()
                provider, binding, s2, model_id = self.models()
                self._svc[name] = DecisionService(self.skills / name, self.state / name, provider=provider, system2=s2,
                                                  arm="pair_step" if s2 is not None else "s1_only",
                                                  binding=binding, model_id=model_id,
                                                  calibration="auto")
            return self._svc[name]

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
                            "calibrated": (d / "system1" / "calibration.json").is_file(),
                            "stale": bool(s.stale_reasons)})
            except Exception as exc:  # noqa: BLE001 - a broken skill is listed with its error, not hidden
                out.append({"name": d.name, "error": str(exc)[:300]})
        return out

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
                "system1_right_on_outcomes": f"{right}/{len(rows)}" if rows else None}

    def decide(self, name: str, situation: str, options: list[str] | None = None, fields: dict | None = None,
               episode_id: str = "", group: str = "") -> dict:
        svc = self.service(name)
        req = {"raw": {"situation": situation, "options": options or [], "fields": fields or {}},
               "observation": {"text": situation, "fields": fields or {},
                               "candidates": {"options": {str(o): str(o) for o in options or []}}},
               "group": group or None}
        if episode_id:
            req["episode_id"] = episode_id
        r = svc.decide(req)
        if r["status"] == "held":
            r["next"] = ("Neither System 1 nor System 2 may decide this. Ask the person, then call record_outcome "
                         "with their answer: that is how the skill learns.")
        else:
            r["next"] = "Act on it if it fits. When you learn what was right, call record_outcome."
        return r

    def outcome(self, name: str, episode_id: str, action: str = "", choice: str = "", label: str = "",
                source: str = "human") -> dict:
        req = {"episode_id": episode_id, "label_source": source}
        if action:
            req["correct"] = {"action": action, "params": {"choice": choice} if choice else {}}
        else:
            req["label"] = label
        return self.service(name).outcome(req)

    def refit(self, name: str, min_labels: int = 50) -> dict:
        from .calibration import record
        from .models import bound_to
        svc = self.service(name)
        path = self.state / name / "decisions.jsonl"
        if not path.is_file():
            return {"refit": False, "why": "no outcomes yet: record some with record_outcome"}
        rows, counts = record.decisions_from_file(path)
        provider, binding, _, model_id = self.models()
        cal = record.build(rows, bound_to(svc.skill, binding, model_id, svc._observer.sha256),
                           source=counts["source"], min_labels=min_labels)
        out = record.write(cal, svc.skill.dir / "system1" / "calibration.json")
        self.service(name, fresh=True)
        return {"refit": True, "out": str(out), "outcomes": counts, "calibration_id": cal.calibration_id,
                "thresholds": {k: v.model_dump() for k, v in cal.thresholds.items()},
                "note": "a threshold of 1.01 means System 1 is not yet trusted at that risk level: more outcomes needed"}

    def close(self):
        for s in self._svc.values():
            s.close()


def build_server(h: Harness):
    from mcp.server import MCPServer
    mcp = MCPServer("s1pair")

    def j(x) -> str:
        return json.dumps(x, indent=1, default=str)

    @mcp.tool()
    def skills() -> str:
        """The System 1 skills this agent has grown: each one's actions, decisions made, outcomes recorded, whether
        it is calibrated. Read-only. Start here."""
        return j(h.list_skills())

    @mcp.tool()
    def skill(name: str) -> str:
        """One skill in detail: instructions, actions and risks, how often System 1 was right on recorded outcomes,
        calibration. Read-only."""
        return j(h.show(name))

    @mcp.tool()
    def new_skill(name: str, description: str, instructions: str, actions: list[dict], when_to_use: str = "",
                  source: str = "") -> str:
        """Write a new System 1 skill for a decision that keeps coming up. name: lowercase-hyphenated.
        description: what it decides and when to use it. instructions: how to decide, in plain words.
        actions: [{name: snake_case, description, risk: read|write|destructive, options?: true, choose?: "..."}];
        an action with options: true takes one of the options passed to `decide` (as its `choice`).
        source: where the need came from (a map item id or a note path), kept in SKILL.md's frontmatter."""
        return j({"created": str(_write_skill(h.skills, name, description, instructions, actions, when_to_use, source))})

    @mcp.tool()
    def decide(skill: str, situation: str, options: list[str] | None = None, fields: dict | None = None,
               episode_id: str = "", group: str = "") -> str:
        """Ask a skill for one decision. situation: what is known now, in plain text. options: the choices, when the
        action picks one. Returns who decided (s1 = the fast local model, s2 = the larger model), the action, its
        confidence, and `held` when a person should decide. Decides only; you act."""
        return j(h.decide(skill, situation, options, fields, episode_id, group))

    @mcp.tool()
    def record_outcome(skill: str, episode_id: str, action: str = "", choice: str = "", label: str = "",
                       source: str = "human") -> str:
        """Record what was right for a decision (episode_id from `decide`): the correct action and choice, or a label
        optimal | acceptable | wrong. source: human (a person said so), oracle (a check), s2_audit, replay."""
        return j(h.outcome(skill, episode_id, action, choice, label, source))

    @mcp.tool()
    def refit(skill: str, min_labels: int = 50) -> str:
        """Fit the skill's calibration from its recorded outcomes, so System 1 takes the decisions it is reliably
        right on and hands over the rest."""
        return j(h.refit(skill, min_labels))

    return mcp


def main(argv: list[str] | None = None) -> int:
    import argparse
    ap = argparse.ArgumentParser(prog="s1pair mcp")
    ap.add_argument("--skills", required=True, help="folder of skills (each a folder with SKILL.md and system1/)")
    ap.add_argument("--state", default=None, help="traces and outcomes; default <skills>/../.s1pair")
    ap.add_argument("--s1-model", default=None)
    ap.add_argument("--s2-model", default=None)
    a = ap.parse_args(argv)
    skills = Path(a.skills)
    h = Harness(skills, Path(a.state) if a.state else skills.parent / ".s1pair", a.s1_model, a.s2_model)
    try:
        build_server(h).run()
    finally:
        h.close()
    return 0
