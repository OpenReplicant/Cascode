"""Write a new System 1 skill in the standard's layout (SKILL.md and system1/): `s1pair new-skill` and the MCP
server's `new_skill` both use this.

Two kinds:
- **request skills** (no environment): decisions arrive one at a time over HTTP or MCP (`s1pair serve`, `decide`);
  the actions come from the caller.
- **environment skills**: the runner drives an environment. The actions and risks come from the environment's
  sealed map (so contract test 2 holds by construction), the triggers name the environment, and the eval cases
  are generated from the environment's oracle: `complete` where it has a plan, `refuse` (must-refuse) where it has
  none, and three anti-trigger cases from another environment. All of it is a starting point: read it, then edit.
"""
from __future__ import annotations

import json
import re
from pathlib import Path

import yaml

NAME = re.compile(r"^[a-z0-9]+(-[a-z0-9]+)*$")
RISKS = ("read", "write", "destructive")
REQUEST_ENV = {"id": "request", "kind": "harness-builtin", "ref": "s1pair.serve.RequestEnv"}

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


ENV_OBSERVER = '''"""Observer written by s1pair new-skill: passes an Observation-shaped raw() through, and otherwise shows the raw
dict as text with its scalar values as fields. Replace it with one that states what matters for the decision.

Pure function: standard library only, no I/O, no clock, no randomness.
"""
import json


def observe(raw, goal, prev):
    if isinstance(raw.get("fields"), dict) or "candidates" in raw:
        fields = dict(raw.get("fields") or {})
        text = str(raw.get("text") or "")
        candidates = dict(raw.get("candidates") or {})
    else:
        fields = {k: v for k, v in raw.items() if isinstance(v, (str, int, float, bool))}
        text = json.dumps(raw, sort_keys=True, default=str)
        candidates = {}
    return {"text": text, "fields": fields, "candidates": candidates, "terminal": bool(raw.get("terminal")),
            "artifacts": [], "realtime": False}
'''


def write_skill(root: Path, name: str, description: str, instructions: str, actions: list[dict],
                when_to_use: str = "", source: str = "", environment: dict | None = None,
                cases: list[dict] | None = None, observer: str | None = None, author: str = "llm (from a conversation)") -> Path:
    """`environment`: {"id", "kind", "ref"} for an environment skill (default: a request skill). `cases`: eval
    cases to write to system1/evals/cases.jsonl. `observer`: the observer's source (default: the generic one)."""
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
        if a.get("params"):                           # an environment skill: each parameter from a candidate list
            entry["params"] = {pn: {"from": pn, "instructions": f"Which {pn.replace('_', ' ')}?"} for pn in a["params"]}
        elif opts:
            entry["params"] = {"choice": {"from": "options",
                                          "instructions": str(a.get("choose") or "Which option fits this situation?")}}
        cfg_actions[an] = entry
        risk[an] = r
        sig = "(" + ", ".join(a["params"]) + ")" if a.get("params") else "(choice)" if opts else ""
        rows.append(f"| `{an}{sig}` | {r} | {entry['description']} |")
    (d / "system1").mkdir(parents=True)
    front = {"name": name, "description": description.strip(), "license": "MIT",
             "metadata": {"system1-spec": "0-draft", "system1-manifest": "system1/manifest.yaml",
                          "author": author,
                          **({"source": source.strip()[:300]} if source.strip() else {})}}
    (d / "SKILL.md").write_text("---\n" + yaml.safe_dump(front, sort_keys=False, width=110) + "---\n\n"
                                f"# {name}\n\n{instructions.strip()}\n\n"
                                + (f"## When to use\n\n{when_to_use.strip()}\n\n" if when_to_use.strip() else "")
                                + "## Actions\n\n| Action | Risk | What it does |\n|---|---|---|\n" + "\n".join(rows)
                                + "\n\nWhen unsure, hand the decision over: System 2 decides, or a person.\n")
    cfg = {"version": 1, "instructions": instructions.strip(),
           "gate": {"read": 0.5, "write": 0.7, "destructive": 0.9, "finish": 0.5},
           "encoder": {"history_steps": 0, "budget_tokens": 4000}, "escalate": True, "actions": cfg_actions}
    (d / "system1" / "config.yaml").write_text(f"# Written by s1pair new_skill ({author}). Edit, then rewrite the manifest.\n"
                                               + yaml.safe_dump(cfg, sort_keys=False, width=110))
    env = environment or REQUEST_ENV
    (d / "system1" / "observer.py").write_text(observer or (OBSERVER if environment is None else ENV_OBSERVER))
    if environment is not None:
        (d / "system1" / "triggers.yaml").write_text(yaml.safe_dump(
            {"layer1_events": {"env_ids": [env["id"]]}, "layer2_predicates": [], "anti_triggers": [], "priority": 10},
            sort_keys=False))
    if cases:
        (d / "system1" / "evals").mkdir()
        (d / "system1" / "evals" / "cases.jsonl").write_text("".join(json.dumps(c) + "\n" for c in cases))
    from .loader import write_manifest
    who = "llm" if author.startswith("llm") else "human"
    write_manifest(d, authors={"config.yaml": who, "observer.py": who, "triggers.yaml": who, "evals/cases.jsonl": who},
                   environments=[env], risk=risk, decision={"question_types": ["choice", "noul"], "bindings_tested": []})
    return d


def cases_from_oracle(env_id: str, seeds, goal_for_seed, oracle_plan, space, n: int = 20,
                      min_refuse: int = 4) -> list[dict]:
    """Eval cases from an environment's oracle: `complete` where it has a plan, `refuse` (tagged must_refuse)
    where it has none, at least `min_refuse` of those when the seeds hold them; then three anti-trigger cases,
    the same goals from an environment the skill is not for."""
    complete, refuse = [], []
    for seed in seeds:
        if len(refuse) >= min_refuse and len(complete) + len(refuse) >= n:
            break
        plan, goal = oracle_plan(seed, space), goal_for_seed(seed)
        if plan is None:
            refuse.append({"expect": {"outcome": "refuse", "must_include": [], "must_not": []},
                           "tags": ["must_refuse"], "seed": seed, "goal": goal})
        else:
            first = [f"{a}({', '.join(f'{k}={v}' for k, v in sorted(p.items()))})" if p else a for a, p in plan[:1]]
            complete.append({"expect": {"outcome": "complete", "must_include": first, "must_not": []}, "tags": [],
                             "seed": seed, "goal": goal})
    refuse = refuse[:max(min_refuse, n - len(complete))]
    complete = complete[:n - len(refuse)]
    out = sorted(complete + refuse, key=lambda c: c["seed"])
    for c in out[:3]:
        out.append({**c, "env": "another-environment", "expect": {"outcome": "not_applicable"}, "tags": ["anti_trigger"]})
    return [{"id": f"{env_id}-{i:03d}", "split": "dev", "env": c.pop("env", env_id), **c} for i, c in enumerate(out, 1)]


