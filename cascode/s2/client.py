"""System 2 (harness-spec §3.2): `respond(packet, skill_md) -> HandoffResponse` (contracts §3.3).

The model writes only the decision part ({mode, action, params, why} or {mode: stop, outcome, why});
the harness fills handoff_id, usage, model and latency from the call itself, then validates the
whole response against the c0 schema. Validation against the packet (feasible action, params inside
the compiled criteria) happens in the controller, so an invalid response is counted, not repaired.
"""
from __future__ import annotations

import json
import os
from typing import Callable, Protocol

from pydantic import TypeAdapter, ValidationError

from ..bindings.chat_decision import ChatDecisionProvider, _extract_json
from ..contracts.models import HandoffResponse

RESPONSE = TypeAdapter(HandoffResponse)

SYSTEM = """You are System 2 in a dual-process agent: the slow, careful decider. A fast System 1 controller handles
routine steps; you are called when it hands off. You receive the skill's full instructions (SKILL.md) and a
handoff packet (JSON): the goal, the current observation, the history, the actions feasible now, and for each
parameter the exact values allowed (in `questions`, key `<action>__<param>`, field `criteria`).
Keys `<action>__requires__<name>` are preconditions the harness checks before the action runs, not parameters.

Reply with exactly one JSON object and nothing else, in one of these forms:
  {"mode": "step", "action": "<one of packet.feasible>", "params": {"<param>": "<a key of that param's criteria>"}, "why": "<= 300 chars"}
  {"mode": "stop", "outcome": "finish", "why": "..."}    -- the goal is already achieved
  {"mode": "stop", "outcome": "abandon", "why": "..."}   -- the goal cannot or must not be done with these actions
Take exactly one action per reply. Give every parameter of the chosen action, using only the allowed values.
A parameter whose question has "type": "text" takes your own words (at most its max_chars); System 1 never
writes those, so a packet with reason "s2_writes" means System 1 chose that action and you write it.
An action with no parameters takes "params": {}. The `next_action` question is System 1's choice of action,
not a parameter: put your action in "action", never in "params".
"escalate", "hand back" or "refuse" in SKILL.md is not an action here: to do that, reply with stop/abandon.

If packet.mode_requested is "hint", do not take the step yourself: reply
  {"mode": "hint", "hint": "<= 300 chars of advice System 1 will see as state.memory.hint", "ttl_steps": <1-10>, "why": "..."}
or a stop form. A step reply is invalid in that case.
If packet.reason is "audit", System 1 has already chosen packet.proposed; reply with the step you would take
yourself (or a stop form), judged independently."""


# For environments where the agent may not end the episode (games: the environment ends it, as in BALROG):
# the same prompt without the stop replies.
_STOP_FORMS = ('  {"mode": "stop", "outcome": "finish", "why": "..."}    -- the goal is already achieved\n'
               '  {"mode": "stop", "outcome": "abandon", "why": "..."}   -- the goal cannot or must not be done with these actions\n')
_ESCALATE_LINE = '"escalate", "hand back" or "refuse" in SKILL.md is not an action here: to do that, reply with stop/abandon.'
SYSTEM_NO_STOP = (SYSTEM.replace(_STOP_FORMS, "")
                  .replace("in one of these forms:", "in this form:")
                  .replace(_ESCALATE_LINE, "The environment ends the episode (when the goal is achieved or the steps "
                                           "run out); you cannot end it: always reply with a step.")
                  .replace("or a stop form. A step reply", "A step reply")
                  .replace(" (or a stop form)", ""))


def system_prompt(agent_stops: bool = True) -> str:
    return SYSTEM if agent_stops else SYSTEM_NO_STOP


class System2(Protocol):
    model: str

    def respond(self, packet: dict, skill_md: str) -> dict: ...


def finish_response(decided: dict, packet: dict, *, usage: dict, model: str, latency_ms: int) -> dict:
    """Wrap the model's decision into a full c0 HandoffResponse; raises ValueError if it is not one."""
    if not isinstance(decided, dict):
        raise ValueError("response is not an object")
    d = {k: v for k, v in decided.items() if k in ("mode", "action", "params", "why", "hint", "ttl_steps", "outcome")}
    if d.get("mode") == "step":
        d.setdefault("params", {})
        if isinstance(d["params"], dict) and isinstance(d.get("action"), str):    # `<action>__<param>`: the
            pre = d["action"] + "__"                                             # question key, not the name
            d["params"] = {(k[len(pre):] if isinstance(k, str) and k.startswith(pre) else k): v
                           for k, v in d["params"].items()}
    d.setdefault("why", "")
    if isinstance(d.get("why"), str):
        d["why"] = d["why"][:500]
    full = {**d, "contract": "c0", "handoff_id": packet["handoff_id"], "usage": usage, "model": model,
            "latency_ms": latency_ms}
    try:
        return RESPONSE.validate_python(full).model_dump()
    except ValidationError as exc:
        raise ValueError(f"not a c0 HandoffResponse: {exc.errors()[:2]}") from exc


REPAIR = ("Your reply was rejected and nothing was executed: {err}\n"
          "Reply again with only the corrected JSON object.")


def _add_usage(a: dict, b: dict) -> dict:
    out = dict(a or {})
    for k, v in (b or {}).items():
        if isinstance(v, (int, float)) and isinstance(out.get(k), (int, float)):
            out[k] = out[k] + v
        elif k not in out or out[k] is None:
            out[k] = v
    return out


class OpenRouterSystem2:
    """Live System 2 over OpenRouter's OpenAI-compatible chat endpoint."""

    def __init__(self, model: str, api_key: str, **kw):
        self.model = model
        self.agent_stops = True         # set by the runner from the environment profile
        from .. import gateway
        from ..bindings.chat_decision import OPENROUTER_CHAT
        url, routed = gateway.chat_target(model, kw.pop("url", OPENROUTER_CHAT))
        self._chat = ChatDecisionProvider(routed, api_key, url=url, **kw)
        g = (os.environ.get("CASCODE_S2_GATEWAY_URL", "").rstrip("/") or gateway.url() or "")
        if g and url.startswith(g):
            self._chat.headers.update(gateway.headers())     # the gateway's key goes only to the gateway
        self.last_prompt: list[dict] | None = None
        self.repair = True              # one repair turn on an invalid reply; False restores c0's no-retry rule

    def prompt(self, packet: dict, skill_md: str) -> list[dict]:
        return [{"role": "system", "content": system_prompt(self.agent_stops)},
                {"role": "user", "content": "SKILL.md:\n\n" + skill_md + "\n\nHandoff packet:\n\n"
                 + json.dumps(packet, ensure_ascii=False, default=str)}]

    def respond(self, packet: dict, skill_md: str) -> dict:
        messages = self.prompt(packet, skill_md)
        self.last_prompt = messages
        content, usage, model, _rid, ms = self._chat.complete(messages)
        out = self._finish(content, packet, usage, model, ms)
        if "invalid" in out and self.repair:
            # one repair turn (harness-spec M9 step 3 item 19); recorded as `repaired`, so invalid rates stay visible
            again = messages + [{"role": "assistant", "content": content},
                                {"role": "user", "content": REPAIR.format(err=out["invalid"])}]
            content2, usage2, model, _rid, ms2 = self._chat.complete(again)
            out = self._finish(content2, packet, _add_usage(usage, usage2), model, ms + ms2)
            out["repaired"] = True
        return out

    @staticmethod
    def _finish(content: str, packet: dict, usage: dict, model: str, ms: int) -> dict:
        try:
            decided = _extract_json(content)
        except (ValueError, json.JSONDecodeError) as exc:
            decided = {"mode": "invalid", "why": f"unparseable: {exc}; {content[:200]!r}"}
        try:
            return finish_response(decided, packet, usage=usage, model=model, latency_ms=ms)
        except ValueError as exc:
            # recorded as s2_invalid by the controller
            return {"invalid": str(exc), "raw": decided, "usage": usage, "model": model, "latency_ms": ms}


class ScriptedSystem2:
    """Responses from a function `(packet, skill_md) -> decision dict`, for offline tests."""

    def __init__(self, fn: Callable[[dict, str], dict], model: str = "scripted/s2"):
        self.fn, self.model = fn, model
        self.prompts: list[tuple[dict, str]] = []

    def respond(self, packet: dict, skill_md: str) -> dict:
        self.prompts.append((packet, skill_md))
        decided = self.fn(packet, skill_md)
        usage = {"input_tokens": len(json.dumps(packet, default=str)) // 4, "output_tokens": 20, "cost_usd": 0.0}
        try:
            return finish_response(decided, packet, usage=usage, model=self.model, latency_ms=1)
        except ValueError as exc:
            return {"invalid": str(exc), "raw": decided, "usage": usage, "model": self.model, "latency_ms": 1}


def plan_system2(plan: list[tuple[str, dict]] | None) -> ScriptedSystem2:
    """Scripted System 2 driving an oracle plan; no plan -> stop/abandon (harness-spec M2: s2_only with the oracle)."""
    queue = list(plan) if plan is not None else None

    def fn(packet, skill_md):
        if queue is None:
            return {"mode": "stop", "outcome": "abandon", "why": "the goal cannot be done with these actions"}
        if packet.get("reason") == "audit":     # M3: agree iff System 1's action is one the plan still needs
            p = packet.get("proposed") or {}
            for action, params in queue:
                if action == p.get("action") and (action == "pick_item" or dict(params) == dict(p.get("params") or {})):
                    return {"mode": "step", "action": p["action"], "params": dict(p.get("params") or {}), "why": "audit: agree"}
            nxt = queue[0] if queue else None
            return ({"mode": "step", "action": nxt[0], "params": dict(nxt[1]), "why": "audit: plan differs"} if nxt
                    else {"mode": "stop", "outcome": "finish", "why": "audit: done"})
        if not queue:
            return {"mode": "stop", "outcome": "finish", "why": "done"}
        action, params = queue.pop(0)
        return {"mode": "step", "action": action, "params": dict(params), "why": "plan"}

    return ScriptedSystem2(fn, model="scripted/oracle-s2")
