"""The system1-skills standard (v0, `../system1-skills/docs/standard.md`): the one skill layout this harness reads and writes.

A standard skill is `SKILL.md` + `system1.yaml` at the top of the folder. This harness maps it so:

    standard core (what the standard's tools read)        what the harness makes of it
    observers.next-action.question (type: choice)         the decision System 1 answers: which action next
    policies.<action>.when.match = <action>               one action of the action space
    policies.<action>.contract.effects[].risk             the action's risk (irreversible -> destructive)
    policies.<action>.when.min_confidence                 the gate threshold of that risk level, before calibration
    policies.<action>.do = scripts/act.py                 returns the decided call; the caller executes it
    fallback: model                                       a refused step goes to System 2

    x-cascode (an extension key; the standard's tools ignore unknown keys)
      instructions, encoder, escalate                     the reflex's text and the state encoder
      actions.<action>.params                             parameters and where their values come from
      actions.<action>.requires                           yes/no preconditions asked when the action is chosen
      state_observer                                      observers/state.py: raw -> the state System 1 sees
      environments, triggers, evals                       where the skill applies, and its eval cases
      pins                                                sha256 of SKILL.md and every file (staleness)

The question observer's adapter for backend `cascode` is `observers/next-action.cascode.yaml`, not a `.py` file: the
standard's reference runner then proposes nothing for it (its section 4) and leaves the decision to the harness,
which is the backend. So under the reference runner such a skill reaches L0 (sound manifest), not L1: no vector
can expect a policy that runner never picks.
"""
from __future__ import annotations

import json
from pathlib import Path

import yaml

MANIFEST = "system1.yaml"
EXT = "x-cascode"
TO_STANDARD_RISK = {"read": "read", "write": "write", "destructive": "irreversible"}
FROM_STANDARD_RISK = {"read": "read", "write": "write", "external": "write", "irreversible": "destructive"}
# not pinned: the manifest itself (it holds the pins), and records the deployment writes
UNPINNED = {MANIFEST, "calibration.json", "calibration.json.sig", "ledger.jsonl"}  # the .sig is the operator's signature
UNPINNED_DIRS = {"cases", "episodes", "__pycache__", ".git"}

ADAPTER = """# Backend cascode: the Dual-Process Harness answers this question with a System 1 decision model, gated by
# calibrated confidence per risk level (x-cascode in system1.yaml). Not a .py adapter, so the system1-skills
# reference runner proposes nothing here and hands the decision on.
backend: cascode
answered_by: harness
"""

ACT = '''"""Policy executable (system1-skills v0, section 4): returns the call System 1 decided. The harness, not this
script, decides; the standard's reference runner calls it only if an adapter it can run matched."""
import json
import sys

request = json.load(sys.stdin)
decided = (request.get("features") or {}).get("decided") or {}
print(json.dumps({"calls": [{"tool": request["policy"], "arguments": decided.get("params") or {}}]}))
'''


def is_standard(skill_dir: Path) -> bool:
    return (Path(skill_dir) / MANIFEST).is_file()


def read_manifest(skill_dir: Path) -> dict:
    doc = yaml.safe_load((Path(skill_dir) / MANIFEST).read_text()) or {}
    if doc.get("system1") != "v0":
        raise ValueError(f"{MANIFEST}: system1 must be v0 (got {doc.get('system1')!r})")
    return doc


def config_dict(doc: dict) -> dict:
    """Our config (core.Config) from a standard manifest: actions from its policies, the rest from x-cascode."""
    ext = doc.get(EXT) or {}
    ext_actions = ext.get("actions") or {}
    actions, gate = {}, dict(ext.get("gate") or {})
    for name, pol in (doc.get("policies") or {}).items():
        if pol.get("status") == "retired":
            continue
        match = (pol.get("when") or {}).get("match") or name
        effects = (pol.get("contract") or {}).get("effects") or []
        risks = [FROM_STANDARD_RISK.get(e.get("risk") or "write", "write") for e in effects] or ["write"]
        risk = max(risks, key=["read", "write", "destructive"].index)      # composition never lowers risk
        a = {"description": str((ext_actions.get(match) or {}).get("description") or match), "risk": risk}
        if (ext_actions.get(match) or {}).get("params"):
            a["params"] = ext_actions[match]["params"]
        if (ext_actions.get(match) or {}).get("requires"):        # preconditions (modules.md, 2026-12-07)
            a["requires"] = ext_actions[match]["requires"]
        actions[match] = a
        mc = (pol.get("when") or {}).get("min_confidence")
        if mc is not None and risk not in gate:
            gate[risk] = float(mc)
    return {"version": int(ext.get("config_version") or 1), "instructions": str(ext.get("instructions") or ""),
            "gate": gate, "encoder": dict(ext.get("encoder") or {}), "escalate": bool(ext.get("escalate", True)),
            "actions": actions, **({"confirm": dict(ext["confirm"])} if isinstance(ext.get("confirm"), dict) else {})}


def risk_map(doc: dict) -> dict[str, str]:
    return {a: x["risk"] for a, x in config_dict(doc)["actions"].items()}


def pinned_files(skill_dir: Path) -> list[str]:
    out = []
    for p in sorted(Path(skill_dir).rglob("*")):
        rel = p.relative_to(skill_dir)
        if p.is_file() and rel.as_posix() not in UNPINNED and not (set(rel.parts) & UNPINNED_DIRS) \
                and rel.as_posix() != "SKILL.md":
            out.append(rel.as_posix())
    return out


def pins(skill_dir: Path) -> dict:
    from .loader import sha256_file, sha256_text_lf
    return {"skill_md_sha256": sha256_text_lf((Path(skill_dir) / "SKILL.md").read_bytes()),
            "files": {rel: sha256_file(Path(skill_dir) / rel) for rel in pinned_files(skill_dir)}}


def staleness(skill_dir: Path, doc: dict, skill_md_sha: str) -> list[str]:
    want = (doc.get(EXT) or {}).get("pins") or {}
    if not want:
        return ["system1.yaml has no x-cascode.pins (run cascode pin)"]
    reasons = []
    if want.get("skill_md_sha256") != skill_md_sha:
        reasons.append("SKILL.md changed since the pins were written")
    got = pins(skill_dir)["files"]
    for rel, sha in (want.get("files") or {}).items():
        if rel not in got:
            reasons.append(f"pinned file {rel} is missing")
        elif got[rel] != sha:
            reasons.append(f"file {rel} does not match its pin")
    for rel in got:
        if rel not in (want.get("files") or {}):
            reasons.append(f"file {rel} is not pinned")
    return reasons


def write_pins(skill_dir: Path) -> Path:
    """Record the current hashes. Call it only after reviewing every file against SKILL.md (the staleness rule)."""
    path = Path(skill_dir) / MANIFEST
    doc = yaml.safe_load(path.read_text()) or {}
    doc.setdefault(EXT, {})["pins"] = pins(skill_dir)
    path.write_text(yaml.safe_dump(doc, sort_keys=False, width=110))
    return path


def write(out: Path, *, name: str, skill_md: str, cfg: dict, environments: list[dict], observer: str | None,
          triggers: dict | None = None, cases: list[dict] | None = None, version: str = "0.1.0") -> Path:
    """Write a skill in the standard layout from our config (core.Config's dict: instructions, gate, encoder,
    escalate, actions with risk, description and params), then pin it."""
    out = Path(out)
    if out.exists():
        raise ValueError(f"skill {out.name!r} already exists")
    actions = cfg.get("actions") or {}
    gate = dict(cfg.get("gate") or {})
    out.mkdir(parents=True)
    (out / "SKILL.md").write_text(skill_md)
    ext: dict = {"spec": "0-draft", "config_version": int(cfg.get("version") or 1),
                 "instructions": str(cfg.get("instructions") or ""), "gate": gate,
                 "encoder": dict(cfg.get("encoder") or {}), "escalate": bool(cfg.get("escalate", True)),
                 "actions": {n: {k: v for k, v in a.items() if k in ("description", "params")} for n, a in actions.items()},
                 "environments": list(environments)}
    (out / "observers").mkdir()
    (out / "observers" / "next-action.cascode.yaml").write_text(ADAPTER)
    if observer:
        (out / "observers" / "state.py").write_text(observer)
        ext["state_observer"] = "observers/state.py"
    if triggers:
        (out / "triggers.yaml").write_text(yaml.safe_dump(triggers, sort_keys=False))
        ext["triggers"] = "triggers.yaml"
    if cases:
        (out / "evals").mkdir()
        (out / "evals" / "cases.jsonl").write_text("".join(json.dumps(c) + "\n" for c in cases))
        ext["evals"] = "evals/cases.jsonl"
    (out / "scripts").mkdir()
    (out / "scripts" / "act.py").write_text(ACT)
    doc = {"system1": "v0", "name": name, "version": version,
           "observers": {"next-action": {
               "question": {"type": "choice", "text": "Which action comes next?",
                            # not a copy of the reflex's text: the decider reads only x-cascode.instructions, and a second
                            # copy here let an edit to the wrong one change nothing (found 2026-12-09, a judged run)
                            "instructions": "Answered by the Cascode harness; its text is x-cascode.instructions in this file.",
                            "options": {n: str(a.get("description") or n) for n, a in actions.items()}},
               "adapters": {"cascode": "observers/next-action.cascode.yaml"}}},
           "policies": {n: {"when": {"observer": "next-action", "match": n,
                                     "min_confidence": float(gate.get(a.get("risk", "write"), 0.7))},
                            "do": "scripts/act.py", "status": "proposed",
                            "contract": {"effects": [{"tool": n, "risk": TO_STANDARD_RISK[a.get("risk", "write")]}]}}
                        for n, a in actions.items()},
           "guards": {"effect_allowlist": True},
           "fallback": "model",
           EXT: ext}
    (out / MANIFEST).write_text(yaml.safe_dump(doc, sort_keys=False, width=110))
    write_pins(out)
    return out


def load_parts(skill_dir: Path) -> dict:
    """What the loader needs from a standard skill."""
    from ..core import Config
    from .loader import sha256_text_lf
    from .triggers import Triggers
    skill_dir = Path(skill_dir)
    doc = read_manifest(skill_dir)
    ext = doc.get(EXT) or {}

    def inside(rel: str | None) -> Path | None:
        if not rel:
            return None
        p = (skill_dir / rel).resolve()
        if skill_dir.resolve() not in p.parents:
            raise ValueError(f"{rel!r} points outside the skill")
        return p if p.is_file() else None

    trig = inside(ext.get("triggers"))
    evals = inside(ext.get("evals"))
    md_sha = sha256_text_lf((skill_dir / "SKILL.md").read_bytes())
    return {"doc": doc, "config": Config.from_dict(config_dict(doc), path=str(skill_dir / MANIFEST)),
            "observer_path": inside(ext.get("state_observer")),
            "triggers_path": trig,
            "triggers": Triggers.from_dict(yaml.safe_load(trig.read_text())) if trig else None,
            "cases": [json.loads(x) for x in evals.read_text().splitlines() if x.strip()] if evals else [],
            "manifest": {"environments": list(ext.get("environments") or []), "risk": risk_map(doc),
                         "spec": ext.get("spec"), "format": "system1-skills v0"},
            "stale_reasons": staleness(skill_dir, doc, md_sha)}
