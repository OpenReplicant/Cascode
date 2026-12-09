"""Building System 1 and System 2 from a model name (the core of the module, not the experiments): the wires a
System 1 slot speaks, the System 2 providers, and what a calibration is bound to. Used by the CLI, the decision
service (`serve`), the MCP server and the experiment runner."""
from __future__ import annotations

import os
from pathlib import Path

from .bindings.chat_decision import ChatDecisionProvider
from .core import openrouter_decider as OpenRouterProvider
from .s2.client import OpenRouterSystem2
from .skill.loader import LoadedSkill

DEFAULT_S1_MODEL = "perplexity/pplx-decider-v1.3:free"    # a decision model on OpenRouter's /api/alpha/decisions


class CostRecordingProvider:
    """Wraps an upstream decisions provider and keeps the `usage.cost` upstream drops (harness-spec §2)."""

    def __init__(self, inner):
        self.inner, self.model = inner, getattr(inner, "model", "")

    def decide(self, state, questions):
        d = self.inner.decide(state, questions)
        cost = ((d.raw or {}).get("usage") or {}).get("cost")
        d.usage = {**d.usage, "cost_usd": float(cost) if cost is not None else None}
        return d
DEFAULT_S2_MODEL = "nim/nvidia/nemotron-3.5-super-vl-120b-a12b"   # NVIDIA NIM: the testing endpoint (the owner, 2026-12-06)
NIM_CHAT = "https://integrate.api.nvidia.com/v1/chat/completions"

def make_s1(s1_wire: str, s1_model: str):
    """(provider, binding); with CASCODE_GRAPH_URL set (a graphboard map's base, e.g.
    http://127.0.0.1:8750/c/tau2-retail), preconditions are asked of the graph first (bindings/graph_first.py)."""
    provider, binding = _make_s1(s1_wire, s1_model)
    graph = os.environ.get("CASCODE_GRAPH_URL")
    if graph:
        from .bindings.graph_first import GraphFirst
        return GraphFirst(provider, graph), f"{binding}+graph"
    return provider, binding


def _make_s1(s1_wire: str, s1_model: str):
    """(provider, binding) for a live System 1: shared by `run_arm` and the decision service (`cascode serve`)."""
    if s1_wire == "local":         # a local GGUF on llama-server, letter logprobs (B7); s1_model = server URL
        from .bindings.local_logprob import LocalLogprobProvider
        url = s1_model if s1_model.startswith("http") else "http://127.0.0.1:8091"
        return LocalLogprobProvider(url, model=_served_model(url)), "B7"
    if s1_wire == "systemone":     # a local decision server (llama.cpp /v1/systemone, B1); s1_model = base URL
        from .core import WireDecider as DecisionProvider
        from .bindings.lazy import LazyQuestions
        from . import gateway
        url = s1_model if s1_model.startswith("http") else "http://127.0.0.1:8092"
        if gateway.url() and not gateway.decider_model():
            raise ValueError("through a gateway the decision model cannot be discovered: set CASCODE_DECIDER_MODEL "
                             "(the id the server reports, e.g. local/<gguf name>)")
        model = gateway.decider_model() or _served_model(url)
        return LazyQuestions(DecisionProvider(gateway.decider_base(url), "/v1/systemone", "none",
                                              model, headers=gateway.headers())), "B1"
    if s1_wire == "decisions":     # the Jev wire, any decision model OpenRouter serves on it
        return CostRecordingProvider(OpenRouterProvider(_key(), s1_model)), "B1"
    if s1_model.startswith("nim/"):            # a chat LLM on NVIDIA NIM directly, key NVIDIA_API_KEY
        key = os.environ.get("NVIDIA_API_KEY")
        if not key:
            raise ValueError("NVIDIA_API_KEY is not set: put it in .env and pass --env-file .env")
        return ChatDecisionProvider(s1_model.split("/", 1)[1], key, url=NIM_CHAT), "B6"
    return ChatDecisionProvider(s1_model, _key()), "B6"      # a chat LLM prompted into the decision contract


def make_s2(s2_model: str):
    """A live System 2 by model prefix: `nim/` (NVIDIA NIM), `claude-code/`, else OpenRouter or a gateway."""
    if s2_model.startswith("claude-code/"):    # a Claude Code session on the user's plan (personal use)
        from .s2.claude_code import ClaudeCodeSystem2
        return ClaudeCodeSystem2(s2_model.split("/", 1)[1])
    if s2_model.startswith("nim/"):            # NVIDIA NIM directly (build.nvidia.com), key NVIDIA_API_KEY
        from . import gateway as _gw
        direct = os.environ.get("CASCODE_S2_DIRECT") == "1"           # System 1 through the gateway, System 2 not
        if not direct and (_gw.url() or os.environ.get("CASCODE_S2_GATEWAY_URL")):     # the gateway's nim provider
            system2 = OpenRouterSystem2(s2_model, "via-gateway")
        else:
            key = os.environ.get("NVIDIA_API_KEY")
            if not key:
                raise ValueError("NVIDIA_API_KEY is not set: put it in .env and pass --env-file .env")
            system2 = OpenRouterSystem2(s2_model.split("/", 1)[1], key, url=NIM_CHAT)
        system2.model = s2_model
        return system2
    from . import gateway as _gw
    return OpenRouterSystem2(s2_model, "via-gateway" if (_gw.url() or os.environ.get("CASCODE_S2_GATEWAY_URL")) else _key())


def s1_model_id(live: bool, s1_wire: str, s1_model: str, policy: str, provider=None) -> str:
    """The System 1 model a calibration binds to: the recorded policy offline, else the configured or served id."""
    if not live:
        return f"recorded/{policy}"
    m = getattr(provider, "model", None) or getattr(getattr(provider, "inner", None), "model", None)
    return str(m or s1_model)


def bound_to(skill: LoadedSkill, binding: str, model: str, observer_sha256: str | None, cascade_hash: str | None = None):
    from .contracts.models import BoundTo
    return BoundTo(binding=binding, model=model, config_version=skill.config.version, config_sha256=skill.config_sha256,
                   observer_sha256=observer_sha256, skill_md_sha256=skill.skill_md_sha256, cascade_hash=cascade_hash)

def _served_model(url: str) -> str:
    import httpx
    try:
        data = httpx.get(f"{url}/v1/models", timeout=10).json().get("data") or []
        return "local/" + Path(str(data[0]["id"])).name if data else "local"
    except Exception:  # noqa: BLE001
        return "local"


def _key() -> str:
    key = os.environ.get("OPENROUTER_API_KEY")
    if not key:
        raise RuntimeError("OPENROUTER_API_KEY is not set (use --env-file)")
    return key
