"""Prompt hook, stage 1 (the user, 2026-12-08): skill triggering that does not depend on the LLM following
instructions. On every user message (Claude Code `UserPromptSubmit`), add the skills this agent has and each one's
latest decisions with their episode_ids, so "that skill" or "those two were right" can be resolved without the agent
remembering to call `skills` and `recent_decisions`.

No model, no ranking: every skill is listed (the "always inject" arm of the triggering benchmark, plan §2c; layer 3,
the decision model choosing the skill, is stage 2). Kept short: at most MAX_SKILLS skills and RECENT decisions each.

Paths: CASCODE_SKILLS / CASCODE_STATE, else the `cascode mcp` server's --skills/--state in the session's MCP config
(`.mcp.json` in the working directory, or the file named by CASCODE_MCP_CONFIG). Nothing found: no output.
Reads files only; prints the hook's JSON on stdout. Never fails the prompt (errors print nothing).
"""
from __future__ import annotations

import json
import os
import sys
from pathlib import Path

MAX_SKILLS, RECENT = 12, 3


def _paths(cwd: str) -> tuple[Path | None, Path | None]:
    skills, state = os.environ.get("CASCODE_SKILLS"), os.environ.get("CASCODE_STATE")
    if not skills:
        for cfg in filter(None, [os.environ.get("CASCODE_MCP_CONFIG"), str(Path(cwd) / ".mcp.json")]):
            try:
                args = json.loads(Path(cfg).read_text())["mcpServers"]["cascode"]["args"]
            except (OSError, KeyError, TypeError, ValueError):
                continue
            if "--skills" in args:
                skills = args[args.index("--skills") + 1]
                if "--state" in args:
                    state = args[args.index("--state") + 1]
                break
    if not skills:
        return None, None
    return Path(skills), Path(state) if state else Path(skills).parent / ".cascode"


def _front(skill_md: Path) -> dict:
    text = skill_md.read_text()
    if not text.startswith("---"):
        return {}
    import yaml
    try:
        return yaml.safe_load(text.split("---", 2)[1]) or {}
    except yaml.YAMLError:
        return {}


def context(cwd: str = ".") -> str:
    from .mcp_server import recent_decisions
    skills, state = _paths(cwd)
    if not skills or not skills.is_dir():
        # silent to the model, visible to whoever runs it: an inline --mcp-config leaves no .mcp.json to read
        print("cascode hook: no skills folder found (set CASCODE_SKILLS and CASCODE_STATE, or CASCODE_MCP_CONFIG)"
              + (f": {skills} does not exist" if skills else ""), file=sys.stderr)
        return ""
    found = sorted(p.parent for p in skills.glob("*/SKILL.md"))[:MAX_SKILLS]
    if not found:
        return ""
    lines = ["System 1 skills (cascode MCP), added by the cascode prompt hook. If the message concerns one of these, use "
             "`decide`; if it says an earlier decision was right or wrong, call `record_outcome` with its episode_id:"]
    for d in found:
        fm = _front(d / "SKILL.md")
        desc = " ".join(str(fm.get("description") or "").split())[:200]
        lines.append(f"- {d.name}: {desc}")
        for r in recent_decisions(state, d.name, RECENT):
            choice = (r.get("params") or {}).get("choice")
            lines.append(f"    episode_id {r['episode_id']}: {(r.get('situation') or '')[:80]!r} -> {r.get('action')}"
                         + (f" ({choice})" if choice else "") + f", by {r.get('actor') or 'held'}"
                         + ("; outcome recorded" if r.get("outcome_recorded") else "; no outcome yet"))
    return "\n".join(lines)


def main() -> int:
    try:
        event = json.loads(sys.stdin.read() or "{}")
        text = context(event.get("cwd") or ".")
    except Exception:  # noqa: BLE001 - a hook must never block the prompt
        return 0
    if text:
        print(json.dumps({"hookSpecificOutput": {"hookEventName": "UserPromptSubmit", "additionalContext": text}}))
    return 0
