"""ClaudeCodeSystem2 offline: a fake query stream stands in for the claude CLI."""
from types import SimpleNamespace as NS

import pytest

from cascode.s2.claude_code import ClaudeCodeSystem2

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
    from cascode.core import DeciderError as ProviderError
    with pytest.raises(ProviderError):
        ClaudeCodeSystem2("haiku", query_fn=_fake("{}", is_error=True)).respond(PACKET, "")


def test_options_strip_api_keys_and_disable_tools(monkeypatch):
    monkeypatch.setenv("ANTHROPIC_API_KEY", "x")
    monkeypatch.setenv("CLAUDE_CODE_OAUTH_TOKEN", "t")
    o = ClaudeCodeSystem2("sonnet")._options()
    assert o.tools == [] and o.max_turns == 1 and o.setting_sources == [] and o.env["ANTHROPIC_API_KEY"] == ""


def test_options_keep_the_users_context_out(monkeypatch):
    """Item 10: with setting_sources=[] alone, requests still carried memory, email, connectors, project path."""
    import os
    from pathlib import Path

    from cascode.s2.claude_code import QUIET_ENV, bare_options
    monkeypatch.setenv("CLAUDE_CODE_OAUTH_TOKEN", "t")
    o = bare_options("", "haiku")
    assert all(o.env[k] == v for k, v in QUIET_ENV.items())
    assert o.extra_args == {"strict-mcp-config": None}
    project, home_cfg = Path(__file__).resolve().parents[1], Path.home() / ".claude"
    for d in (Path(o.cwd), Path(o.env["CLAUDE_CONFIG_DIR"])):
        assert d.is_dir()
        assert project not in d.parents and d != project and home_cfg not in d.parents and d != home_cfg
    assert o.cwd != o.env["CLAUDE_CONFIG_DIR"] and not os.listdir(o.cwd)


def test_options_need_a_plan_token(monkeypatch):
    from cascode.s2.claude_code import bare_options
    monkeypatch.delenv("CLAUDE_CODE_OAUTH_TOKEN", raising=False)
    with pytest.raises(RuntimeError, match="claude setup-token"):
        bare_options("", "haiku")


def test_hint_reply_and_the_prompt_says_how():
    from cascode.s2.client import SYSTEM
    assert '"mode": "hint"' in SYSTEM and "mode_requested" in SYSTEM and '"audit"' in SYSTEM
    s2 = ClaudeCodeSystem2("haiku", query_fn=_fake('{"mode":"hint","hint":"pack next","ttl_steps":2,"why":"items picked"}'))
    r = s2.respond({**PACKET, "mode_requested": "hint"}, "SKILL")
    assert r["mode"] == "hint" and r["hint"] == "pack next" and r["ttl_steps"] == 2


def test_thinking_option_keeps_only_thinking(monkeypatch):
    monkeypatch.setenv("CLAUDE_CODE_OAUTH_TOKEN", "x")
    from cascode.s2.claude_code import QUIET_ENV, ClaudeCodeSystem2, bare_options
    on = bare_options("", "haiku", thinking=True).env
    off = bare_options("", "haiku").env
    assert "CLAUDE_CODE_DISABLE_THINKING" not in on and off["CLAUDE_CODE_DISABLE_THINKING"] == "1"
    assert all(on[k] == v for k, v in QUIET_ENV.items() if k != "CLAUDE_CODE_DISABLE_THINKING")
    s2 = ClaudeCodeSystem2("haiku+thinking")
    assert (s2.model, s2.thinking, s2.label) == ("haiku", True, "haiku+thinking")
    with pytest.raises(ValueError):
        ClaudeCodeSystem2("haiku+fast")


def test_isolated_dirs_are_safe_across_worker_threads(monkeypatch):
    import threading
    from cascode.s2 import claude_code as cc
    monkeypatch.setattr(cc, "_isolated", {})
    out, errs = [], []

    def go():
        try:
            out.append(cc._isolated_dirs())
        except Exception as exc:  # noqa: BLE001
            errs.append(exc)
    ts = [threading.Thread(target=go) for _ in range(16)]
    [t.start() for t in ts]
    [t.join() for t in ts]
    assert not errs and len(set(out)) == 1


def test_one_repair_turn_fixes_an_over_long_hint_and_is_recorded():
    """BabyAI pair_hint: Haiku's hints went over 300 characters and ended 33/50 episodes (harness-spec item 19)."""
    from cascode.s2.claude_code import ClaudeCodeSystem2
    replies = iter(['{"mode": "hint", "hint": "' + "x" * 400 + '", "ttl_steps": 3, "why": "w"}',
                    '{"mode": "hint", "hint": "short", "ttl_steps": 3, "why": "w"}'])
    prompts = []

    async def ask(p):
        prompts.append(p)
        return next(replies), {"input_tokens": 10, "output_tokens": 5, "cost_usd": None}, "haiku", 1
    s2 = ClaudeCodeSystem2("haiku")
    s2._ask = ask
    out = s2.respond({"handoff_id": "h1", "feasible": []}, "skill")
    assert out["hint"] == "short" and out["repaired"] is True and "invalid" not in out
    assert out["usage"]["input_tokens"] == 20
    assert "at most 300 characters" in prompts[1] and "x" * 50 in prompts[1]


def test_repair_can_be_turned_off_and_a_second_invalid_reply_stays_invalid():
    from cascode.s2.claude_code import ClaudeCodeSystem2
    long = '{"mode": "hint", "hint": "' + "x" * 400 + '", "ttl_steps": 3, "why": "w"}'
    calls = []

    async def ask(p):
        calls.append(p)
        return long, {"input_tokens": 1, "output_tokens": 1, "cost_usd": None}, "haiku", 1
    s2 = ClaudeCodeSystem2("haiku")
    s2._ask = ask
    out = s2.respond({"handoff_id": "h1", "feasible": []}, "skill")
    assert "invalid" in out and out["repaired"] is True and len(calls) == 2
    s2.repair, calls[:] = False, []
    out = s2.respond({"handoff_id": "h1", "feasible": []}, "skill")
    assert "invalid" in out and "repaired" not in out and len(calls) == 1
