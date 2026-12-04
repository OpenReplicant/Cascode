"""System 2 through the Claude Agent SDK (a Claude Code session, billed to the user's Claude plan).

Personal use only: Anthropic permits plan (subscription) auth for one's own scripts, not for products
serving other users (code.claude.com legal-and-compliance). If ANTHROPIC_API_KEY is set, Claude Code
uses it instead of the plan, so this client removes it from the child's environment.

The session is configured to be a bare model call, not an agent:
- `system_prompt` = the System 2 text (replaces Claude Code's own system prompt),
- `tools=[]` (no built-in tools), `max_turns=1`, `setting_sources=[]` (no CLAUDE.md, no user settings).
Each call starts a fresh `claude` process, which adds start-up time to the measured latency.
"""
from __future__ import annotations

import asyncio
import json
import os
import time

from ..bindings.chat_decision import _extract_json
from .client import SYSTEM, finish_response


class ClaudeCodeSystem2:
    def __init__(self, model: str = "haiku", *, query_fn=None, timeout_s: float = 300.0):
        self.model = model
        self.timeout_s = timeout_s
        self._query = query_fn          # tests inject a fake; None -> claude_agent_sdk.query
        self.last_prompt: str | None = None

    @staticmethod
    def prompt(packet: dict, skill_md: str) -> str:
        return ("SKILL.md:\n\n" + skill_md + "\n\nHandoff packet:\n\n" + json.dumps(packet, ensure_ascii=False, default=str))

    def _options(self):
        from claude_agent_sdk import ClaudeAgentOptions
        env = {k: "" for k in ("ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN") if os.environ.get(k)}
        return ClaudeAgentOptions(system_prompt=SYSTEM, tools=[], allowed_tools=[], max_turns=1, model=self.model,
                                  setting_sources=[], env=env)

    async def _ask(self, prompt: str) -> tuple[str, dict, str, int]:
        if self._query is None:
            from claude_agent_sdk import query
        else:
            query = self._query
        text, usage, model, ms = "", {}, self.model, 0
        async for msg in query(prompt=prompt, options=self._options() if self._query is None else None):
            kind = type(msg).__name__
            if kind == "AssistantMessage":
                model = getattr(msg, "model", None) or model
                for block in getattr(msg, "content", []) or []:
                    if type(block).__name__ == "TextBlock":
                        text += block.text
            elif kind == "ResultMessage":
                if getattr(msg, "is_error", False):
                    raise RuntimeError(f"claude session error: {getattr(msg, 'errors', None) or getattr(msg, 'result', '')}")
                u = getattr(msg, "usage", None) or {}
                usage = {"input_tokens": int(u.get("input_tokens") or 0) + int(u.get("cache_read_input_tokens") or 0)
                         + int(u.get("cache_creation_input_tokens") or 0),
                         "output_tokens": int(u.get("output_tokens") or 0),
                         # notional: what the call would cost on the API; plan usage is not billed per token
                         "cost_usd": getattr(msg, "total_cost_usd", None)}
                ms = int(getattr(msg, "duration_ms", 0) or 0)
                text = text or (getattr(msg, "result", None) or "")
        return text, usage, model, ms

    def respond(self, packet: dict, skill_md: str) -> dict:
        from ..core import DeciderError as ProviderError
        prompt = self.prompt(packet, skill_md)
        self.last_prompt = prompt
        t0 = time.time()
        try:
            text, usage, model, ms = asyncio.run(asyncio.wait_for(self._ask(prompt), self.timeout_s))
        except Exception as exc:  # noqa: BLE001 - any session failure is a provider failure
            raise ProviderError(f"claude ({self.model}): {type(exc).__name__}: {exc}") from exc
        wall_ms = int((time.time() - t0) * 1000)      # includes process start-up; reported as latency
        usage = usage or {"input_tokens": 0, "output_tokens": 0, "cost_usd": None}
        try:
            decided = _extract_json(text)
        except (ValueError, json.JSONDecodeError) as exc:
            decided = {"mode": "invalid", "why": f"unparseable: {exc}; {text[:200]!r}"}
        try:
            return finish_response(decided, packet, usage=usage, model=f"claude-code/{model}", latency_ms=wall_ms)
        except ValueError as exc:
            return {"invalid": str(exc), "raw": decided, "usage": usage, "model": f"claude-code/{model}",
                    "latency_ms": wall_ms}
