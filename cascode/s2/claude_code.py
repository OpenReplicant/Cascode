"""System 2 through the Claude Agent SDK (a Claude Code session, billed to the user's Claude plan).

Personal use only: Anthropic permits plan (subscription) auth for one's own scripts, not for products
serving other users (code.claude.com legal-and-compliance). If ANTHROPIC_API_KEY is set, Claude Code
uses it instead of the plan, so this client removes it from the child's environment.

The session is configured to be a bare model call, not an agent:
- `system_prompt` = the System 2 text (replaces Claude Code's own system prompt),
- `tools=[]` (no built-in tools), `max_turns=1`, `setting_sources=[]` (no CLAUDE.md, no user settings),
- an empty config dir, an empty working dir and the switches in QUIET_ENV (`bare_options`), because
  `setting_sources=[]` alone still sent the auto-memory index, the user's email, connector tools and the
  project path.
Each call starts a fresh `claude` process, which adds start-up time to the measured latency.
"""
from __future__ import annotations

import asyncio
import json
import os
import time

from ..bindings.chat_decision import _extract_json
from .client import REPAIR, _add_usage, finish_response, system_prompt


TOKEN_VAR = "CLAUDE_CODE_OAUTH_TOKEN"
# Switches that keep Claude Code's own context out of the request (verified on CLI 2.1.332 by recording the
# requests at a local ANTHROPIC_BASE_URL; harness-spec "Changes ... M9 step 2" item 10).
QUIET_ENV = {
    "CLAUDE_CODE_DISABLE_AUTO_MEMORY": "1",          # the auto-memory index
    "CLAUDE_CODE_DISABLE_CLAUDE_MDS": "1",           # CLAUDE.md files
    "ENABLE_CLAUDEAI_MCP_SERVERS": "false",          # claude.ai connectors: their tools and instructions
    "CLAUDE_CODE_DISABLE_THINKING": "1",             # adaptive thinking
    "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC": "1",  # the extra session-naming call, telemetry
}
_isolated: dict = {}
_isolated_lock = __import__("threading").Lock()


def _isolated_dirs() -> tuple[str, str]:
    """An empty config dir (no account profile, so no email; no memory, settings or session logs in ~/.claude)
    and an empty working dir (the environment block names it instead of the project). One pair per process."""
    with _isolated_lock:            # episodes run in worker threads (--workers); one pair for all of them
        if not _isolated:
            import atexit
            import tempfile
            for name in ("config", "cwd"):
                d = tempfile.TemporaryDirectory(prefix=f"cascode-claude-{name}-")
                atexit.register(d.cleanup)
                _isolated[name] = d
        return _isolated["config"].name, _isolated["cwd"].name


def bare_options(system_prompt: str, model: str, *, thinking: bool = False):
    """Agent SDK options for a bare model call on the user's plan: no tools, one turn, none of the user's context.

    Auth is a long-lived plan token (`claude setup-token`) in CLAUDE_CODE_OAUTH_TOKEN: the user's own config
    cannot be used, because its account profile is what puts the email into every request. What stays (no switch
    found that keeps plan login): the SDK identity line before the system prompt, and an environment block
    (the empty working dir, OS, model name, date).

    `thinking=True` keeps Claude Code's default adaptive thinking (everything else stays quiet). Haiku on BabyAI
    test seeds 0-49: 39/50 without it, 46/50 in the earlier run that had it (harness-spec M9 step 3 item 6)."""
    from claude_agent_sdk import ClaudeAgentOptions
    if not os.environ.get(TOKEN_VAR):
        raise RuntimeError(f"{TOKEN_VAR} is not set: run `claude setup-token` and put the token in .env "
                           "(then pass --env-file .env)")
    config_dir, cwd = _isolated_dirs()
    env = {k: "" for k in ("ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN") if os.environ.get(k)}
    env.update(QUIET_ENV, CLAUDE_CONFIG_DIR=config_dir)
    from .. import gateway
    env.update(gateway.claude_env())        # through the operator's gateway, counted there, when one is named
    if thinking:
        env.pop("CLAUDE_CODE_DISABLE_THINKING")
    return ClaudeAgentOptions(system_prompt=system_prompt, tools=[], allowed_tools=[], max_turns=1, model=model,
                              setting_sources=[], env=env, cwd=cwd, extra_args={"strict-mcp-config": None})


class ClaudeCodeSystem2:
    def __init__(self, model: str = "haiku", *, query_fn=None, timeout_s: float = 300.0):
        # "haiku+thinking": the same model with Claude Code's adaptive thinking left on
        self.model, _, flag = model.partition("+")
        if flag not in ("", "thinking"):
            raise ValueError(f"unknown Claude Code model option {flag!r} (known: +thinking)")
        self.thinking = flag == "thinking"
        self.label = model
        self._suffix = "+thinking" if self.thinking else ""
        self.agent_stops = True         # set by the runner from the environment profile
        self.repair = True              # one repair turn on an invalid reply (harness-spec M9 step 3 item 19)
        self.timeout_s = timeout_s
        self._query = query_fn          # tests inject a fake; None -> claude_agent_sdk.query
        self.last_prompt: str | None = None

    @staticmethod
    def prompt(packet: dict, skill_md: str) -> str:
        return ("SKILL.md:\n\n" + skill_md + "\n\nHandoff packet:\n\n" + json.dumps(packet, ensure_ascii=False, default=str))

    def _options(self):
        return bare_options(system_prompt(self.agent_stops), self.model, thinking=self.thinking)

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
                         "cached_input_tokens": int(u.get("cache_read_input_tokens") or 0),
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
        out = self._finish(text, packet, usage, model, wall_ms)
        if "invalid" in out and self.repair:
            # one repair turn (harness-spec M9 step 3 item 19). A one-turn call has no history, so the rejected
            # reply and the reason travel in the prompt. Recorded as `repaired`.
            again = (prompt + "\n\nYour previous reply:\n\n" + text[:4000] + "\n\n" + REPAIR.format(err=out["invalid"]))
            t1 = time.time()
            try:
                text2, usage2, model, _ms = asyncio.run(asyncio.wait_for(self._ask(again), self.timeout_s))
            except Exception as exc:  # noqa: BLE001
                raise ProviderError(f"claude ({self.model}): {type(exc).__name__}: {exc}") from exc
            out = self._finish(text2, packet, _add_usage(usage, usage2), model,
                               wall_ms + int((time.time() - t1) * 1000))
            out["repaired"] = True
        return out

    def _finish(self, text: str, packet: dict, usage: dict, model: str, wall_ms: int) -> dict:
        try:
            decided = _extract_json(text)
        except (ValueError, json.JSONDecodeError) as exc:
            decided = {"mode": "invalid", "why": f"unparseable: {exc}; {text[:200]!r}"}
        try:
            return finish_response(decided, packet, usage=usage, model=f"claude-code/{model}{self._suffix}", latency_ms=wall_ms)
        except ValueError as exc:
            return {"invalid": str(exc), "raw": decided, "usage": usage, "model": f"claude-code/{model}{self._suffix}",
                    "latency_ms": wall_ms}
