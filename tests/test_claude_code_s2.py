"""ClaudeCodeSystem2 offline: a fake query stream stands in for the claude CLI."""
from types import SimpleNamespace as NS

from s1pair.s2.claude_code import ClaudeCodeSystem2

PACKET = {"handoff_id": "r-h3", "feasible": ["pack"], "questions": {}}


def _fake(text, is_error=False):
    class AssistantMessage(NS): pass
    class TextBlock(NS): pass
    class ResultMessage(NS): pass

    async def query(prompt, options):
        yield AssistantMessage(model="claude-haiku-x", content=[TextBlock(text=text)])
        yield ResultMessage(is_error=is_error, errors=["boom"] if is_error else None, result=text, duration_ms=900,
                            total_cost_usd=0.001, usage={"input_tokens": 10, "cache_read_input_tokens": 90,
                                                         "output_tokens": 30})
    return query


def test_parses_a_step_and_counts_cached_input():
    s2 = ClaudeCodeSystem2("haiku", query_fn=_fake('Sure.\n{"mode":"step","action":"pack","params":{},"why":"next"}'))
    r = s2.respond(PACKET, "SKILL")
    assert r["mode"] == "step" and r["action"] == "pack" and r["handoff_id"] == "r-h3"
    assert r["usage"]["input_tokens"] == 100 and r["model"] == "claude-code/claude-haiku-x"
    assert "SKILL.md:\n\nSKILL" in s2.last_prompt


def test_garbage_is_invalid_not_repaired():
    r = ClaudeCodeSystem2("haiku", query_fn=_fake("I would pack it.")).respond(PACKET, "")
    assert "invalid" in r


def test_session_error_is_a_provider_error():
    import pytest
    from s1pair.core import DeciderError as ProviderError
    with pytest.raises(ProviderError):
        ClaudeCodeSystem2("haiku", query_fn=_fake("{}", is_error=True)).respond(PACKET, "")


def test_options_strip_api_keys_and_disable_tools(monkeypatch):
    monkeypatch.setenv("ANTHROPIC_API_KEY", "x")
    o = ClaudeCodeSystem2("sonnet")._options()
    assert o.tools == [] and o.max_turns == 1 and o.setting_sources == [] and o.env["ANTHROPIC_API_KEY"] == ""


def test_hint_reply_and_the_prompt_says_how():
    from s1pair.s2.client import SYSTEM
    assert '"mode": "hint"' in SYSTEM and "mode_requested" in SYSTEM and '"audit"' in SYSTEM
    s2 = ClaudeCodeSystem2("haiku", query_fn=_fake('{"mode":"hint","hint":"pack next","ttl_steps":2,"why":"items picked"}'))
    r = s2.respond({**PACKET, "mode_requested": "hint"}, "SKILL")
    assert r["mode"] == "hint" and r["hint"] == "pack next" and r["ttl_steps"] == 2
