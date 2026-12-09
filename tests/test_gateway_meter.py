"""Routing through the operator's gateway, and the bifrost meter (harness-spec M9 step 3 item 15). Offline: the
admin API is faked and the gateway's log is a temporary SQLite table with the columns the meter reads."""
import importlib.util
import json
import sqlite3

import pytest

from cascode import gateway


@pytest.fixture
def clean_env(monkeypatch):
    for k in ("CASCODE_GATEWAY_URL", "MORPHOGEN_GATEWAY", "CASCODE_GATEWAY_KEY", "CASCODE_DECIDER_MODEL", "CASCODE_S2_GATEWAY_URL"):
        monkeypatch.delenv(k, raising=False)
    return monkeypatch


def test_off_unless_a_gateway_is_named(clean_env):
    assert gateway.url() is None and gateway.headers() == {} and gateway.claude_env() == {}
    assert gateway.decider_base("http://127.0.0.1:8092") == "http://127.0.0.1:8092"
    assert gateway.chat_target("x/y:free", "https://openrouter.ai/api/v1/chat/completions")[1] == "x/y:free"


def test_on_every_client_routes_through_it_with_the_runs_key(clean_env):
    clean_env.setenv("MORPHOGEN_GATEWAY", "http://gateway:8080/")
    clean_env.setenv("CASCODE_GATEWAY_KEY", "sk-bf-run-key-123456")
    assert gateway.decider_base("http://127.0.0.1:8092") == "http://gateway:8080/openai_passthrough"
    assert gateway.headers() == {"x-bf-vk": "sk-bf-run-key-123456"}
    assert gateway.claude_env() == {"ANTHROPIC_BASE_URL": "http://gateway:8080/anthropic_passthrough",
                                    "ANTHROPIC_CUSTOM_HEADERS": "x-bf-vk: sk-bf-run-key-123456"}
    assert gateway.chat_target("x/y:free", "unused") == ("http://gateway:8080/v1/chat/completions", "openrouter/x/y:free")


def test_claude_code_options_carry_the_gateway(clean_env, tmp_path):
    clean_env.setenv("CLAUDE_CODE_OAUTH_TOKEN", "t" * 20)
    clean_env.setenv("CASCODE_GATEWAY_URL", "http://127.0.0.1:8081")
    clean_env.setenv("CASCODE_GATEWAY_KEY", "sk-bf-run-key-123456")
    from cascode.s2.claude_code import bare_options
    env = bare_options("sys", "haiku").env
    assert env["ANTHROPIC_BASE_URL"] == "http://127.0.0.1:8081/anthropic_passthrough"
    assert env["ANTHROPIC_CUSTOM_HEADERS"] == "x-bf-vk: sk-bf-run-key-123456"


def _meter():
    spec = importlib.util.spec_from_file_location("bifrost_meter", "scripts/morphogen/bifrost_meter.py")
    m = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(m)
    return m


def test_meter_counts_one_runs_key_and_deletes_it(tmp_path, monkeypatch):
    m = _meter()
    db = tmp_path / "logs.db"
    with sqlite3.connect(db) as c:
        c.execute("create table logs (provider, model, status, virtual_key_name, prompt_tokens, completion_tokens, "
                  "cost, latency)")
    (tmp_path / "admin").write_text("admin:pw")
    monkeypatch.setenv("CASCODE_METER_ADMIN_FILE", str(tmp_path / "admin"))
    monkeypatch.setenv("CASCODE_METER_LOGS_DB", str(db))
    monkeypatch.setenv("CASCODE_METER_STATE", str(tmp_path / "state"))
    monkeypatch.setenv("CASCODE_METER_ALLOW", json.dumps({"openai": ["local/m.gguf"], "anthropic": ["regex:claude-haiku.*"]}))
    monkeypatch.setattr(m.time, "sleep", lambda s: None)
    calls = []

    def api(s, method, path, body=None):
        calls.append((method, path, body))
        return {"virtual_key": {"id": "vk1", "name": body["name"], "value": "sk-bf-" + "x" * 36}} if method == "POST" else {}
    monkeypatch.setattr(m, "_api", api)

    assert m.open_run("r1") == {"env": {"CASCODE_GATEWAY_KEY": "sk-bf-" + "x" * 36}}
    assert calls[0][2]["provider_configs"][0] == {"provider": "openai", "allowed_models": ["local/m.gguf"], "key_ids": ["*"]}
    rows = [("openai", "local/m.gguf", "success", "morphogen-run-r1", 0, 0, 0, 300)] * 6 + \
           [("anthropic", "claude-haiku-5-5", "success", "morphogen-run-r1", 2000, 10, 0.0004, 1200)] * 2 + \
           [("anthropic", "claude-haiku-5-5", "error", "morphogen-run-r1", 0, 0, 0, 5)] + \
           [("anthropic", "claude-haiku-5-5", "success", "morphogen-run-OTHER", 2000, 10, 0.0004, 1200)] * 5
    with sqlite3.connect(db) as c:
        c.executemany("insert into logs values (?,?,?,?,?,?,?,?)", rows)
    out = m.close_run("r1")
    assert out == {"calls": 3, "errors": 1, "tokens": 4020, "cost": pytest.approx(0.0008), "latency_ms": 2405.0,
                   "s1_calls": 6}
    assert calls[-1] == ("DELETE", "/api/governance/virtual-keys/vk1", None)
    assert not (tmp_path / "state" / "r1.json").exists()


def test_meter_refuses_bad_run_ids_and_an_empty_allow_list(tmp_path, monkeypatch):
    m = _meter()
    (tmp_path / "admin").write_text("admin:pw")
    monkeypatch.setenv("CASCODE_METER_ADMIN_FILE", str(tmp_path / "admin"))
    monkeypatch.setenv("CASCODE_METER_LOGS_DB", str(tmp_path / "logs.db"))
    monkeypatch.setenv("CASCODE_METER_ALLOW", "{}")
    with pytest.raises(SystemExit, match="allows nothing"):
        m.open_run("r1")
    with pytest.raises(SystemExit, match="bad run id"):
        m._name("r1; rm -rf /")


def test_a_system2_only_gateway_leaves_system1_direct(clean_env):
    clean_env.setenv("CASCODE_S2_GATEWAY_URL", "http://127.0.0.1:8080")
    assert gateway.decider_base("http://127.0.0.1:8092") == "http://127.0.0.1:8092"
    assert gateway.chat_target("groq/openai/gpt-oss-120b", "unused") == ("http://127.0.0.1:8080/v1/chat/completions",
                                                                         "groq/openai/gpt-oss-120b")
    assert gateway.chat_target("nvidia/nemotron-3.5-super-vl:free", "unused")[1] == "openrouter/nvidia/nemotron-3.5-super-vl:free"
