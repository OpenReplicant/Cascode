"""Routing every model call through the operator's gateway (bifrost), so calls are counted there, not by the run.

Off unless a gateway is named. On, every client routes through it with the run's virtual key in `x-bf-vk`:
  System 1 (decision server)   {gateway}/openai_passthrough + /v1/systemone   (bifrost's openai provider points at it)
  System 2, Claude Code        ANTHROPIC_BASE_URL={gateway}/anthropic_passthrough (the plan login is forwarded)
  System 2, OpenRouter         {gateway}/v1/chat/completions, model "openrouter/<id>"

Environment (Morphogen sets the first two for a judged run; docs/integrations/morphogen-cells.md "Metering"):
  MORPHOGEN_GATEWAY or CASCODE_GATEWAY_URL   the gateway's base URL
  CASCODE_GATEWAY_KEY                       the run's virtual key (from the meter's `open`)
  CASCODE_S2_DIRECT=1                       System 2 calls its provider directly even when a gateway is named (the
                                           gateway's own request limit then applies to System 1 only)
  CASCODE_S2_GATEWAY_URL                    System 2 chat calls only, through this gateway (System 1 stays direct): for
                                           providers whose key lives only in the gateway, e.g. `groq/openai/gpt-oss-120b`
  CASCODE_DECIDER_MODEL                     the decision model's id, pinned by the operator: through the gateway a
                                           request must name an allowed model, so it cannot be discovered there
Verified on 2026-12-06 against maximhq/bifrost:latest (harness-spec M9 step 3 item 15).
"""
from __future__ import annotations

import os

KEY_HEADER = "x-bf-vk"


def url() -> str | None:
    u = os.environ.get("CASCODE_GATEWAY_URL") or os.environ.get("MORPHOGEN_GATEWAY")
    return u.rstrip("/") if u else None


def key() -> str | None:
    return os.environ.get("CASCODE_GATEWAY_KEY") or None


def headers() -> dict[str, str]:
    k = key()
    return {KEY_HEADER: k} if (url() and k) else {}


def decider_base(direct: str) -> str:
    """The base URL to put before /v1/systemone: the gateway's passthrough when one is named, else `direct`."""
    g = url()
    return f"{g}/openai_passthrough" if g else direct


def decider_model() -> str | None:
    return os.environ.get("CASCODE_DECIDER_MODEL") or None


def claude_env() -> dict[str, str]:
    """Extra environment for a Claude Code call: through the gateway when one is named."""
    g = url()
    if not g:
        return {}
    env = {"ANTHROPIC_BASE_URL": f"{g}/anthropic_passthrough"}
    k = key()
    if k:
        env["ANTHROPIC_CUSTOM_HEADERS"] = f"{KEY_HEADER}: {k}"
    return env


GATEWAY_PROVIDERS = ("openrouter/", "groq/", "gemini/", "nim/", "cloudflare/")


def chat_target(model: str, direct_url: str) -> tuple[str, str]:
    """(url, model) for a System 2 chat call. Through a gateway: bifrost's chat endpoint and a provider-prefixed
    model name (a bare OpenRouter id gets `openrouter/`; `groq/...` and the like are kept)."""
    g = os.environ.get("CASCODE_S2_GATEWAY_URL", "").rstrip("/") or url()
    if not g or os.environ.get("CASCODE_S2_DIRECT") == "1":       # System 2 direct, System 1 may still use the gateway
        return direct_url, model
    return f"{g}/v1/chat/completions", model if model.startswith(GATEWAY_PROVIDERS) else f"openrouter/{model}"
