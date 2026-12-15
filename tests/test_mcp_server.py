"""The harness as an MCP server (cascode/mcp_server.py), offline: a skill grown from nothing, decided, corrected, refit."""
import asyncio
import json

import pytest

from cascode.core import RecordedDecider
from cascode.mcp_server import Harness, _write_skill, build_server
from cascode.s2.client import ScriptedSystem2


def policy(pick, p):
    def f(state, questions):
        out = {}
        for k, q in questions.items():
            crit = list(q.get("criteria") or {})
            choice = pick if pick in crit else crit[0]
            n = len(crit)
            out[k] = {"type": "choice", "choice": choice,
                      "probabilities": {c: (p if c == choice else (1 - p) / max(n - 1, 1)) for c in crit},
                      "confidence": max(0.0, (p - 1 / n) / (1 - 1 / n)) if n > 1 else 1.0}
        return out
    return f


ACTIONS = [{"name": "route", "description": "send the ticket to a team", "risk": "write", "options": True}]


@pytest.fixture
def harness(tmp_path):
    made = []

    def make(pick, p, s2=None, **kw):
        h = Harness(tmp_path / "skills", tmp_path / "state", **kw)
        h._models = (RecordedDecider(policy(pick, p)), "B1", s2, "recorded/test")
        made.append(h)
        return h
    yield make
    for h in made:
        h.close()


def test_a_skill_grown_from_a_conversation_loads_and_is_listed(harness):
    h = harness("billing", 0.95)
    _write_skill(h.skills, "ticket-routing", "Route a support ticket to the team that handles it.",
                 "Read the ticket and pick the team whose work it is.", ACTIONS, source="notes/2026-12-07-support.md")
    assert "source: notes/2026-12-07-support.md" in (h.skills / "ticket-routing" / "SKILL.md").read_text()
    (row,) = h.list_skills()
    assert row["name"] == "ticket-routing" and row["actions"] == ["route"] and not row["stale"]
    with pytest.raises(ValueError, match="already exists"):
        _write_skill(h.skills, "ticket-routing", "x", "y", ACTIONS)
    with pytest.raises(ValueError, match="name"):
        _write_skill(h.skills, "Bad Name", "x", "y", ACTIONS)


def test_decide_record_outcome_refit(harness, monkeypatch):
    monkeypatch.setenv("CASCODE_CALIBRATION_KEY", "operator-test-key")     # the server's: refit signs, the record is used
    h = harness("billing", 0.95, min_labels=2)                              # the operator's setting, not the agent's
    _write_skill(h.skills, "ticket-routing", "Route a support ticket.", "Pick the team.", ACTIONS)
    r = h.decide("ticket-routing", "Ticket: I was charged twice this month.", options=["billing", "tech"],
                 episode_id="t1")
    assert r["status"] == "decided" and r["actor"] == "s1" and r["params"] == {"choice": "billing"}
    line = h.outcome("ticket-routing", "t1", action="route", choice="billing")
    assert line["label"] == "optimal" and line["label_source"] == "human"
    for i in range(3):
        h.decide("ticket-routing", f"Ticket {i}: refund please", options=["billing", "tech"], episode_id=f"u{i}")
        h.outcome("ticket-routing", f"u{i}", action="route", choice="tech")
    out = h.refit("ticket-routing")
    assert out["refit"] and out["outcomes"]["lines"] == 4 and out["in_use"]
    assert h.show("ticket-routing")["system1_right_on_outcomes"] == "1/4"


def test_held_says_ask_the_person(harness):
    h = harness("billing", 0.40, s2=ScriptedSystem2(lambda packet, md: {"mode": "nonsense"}))
    _write_skill(h.skills, "ticket-routing", "Route a support ticket.", "Pick the team.", ACTIONS)
    r = h.decide("ticket-routing", "Ticket: ???", options=["billing", "tech"], episode_id="h1")
    assert r["status"] == "held" and "Ask the person" in r["next"]
    assert h.recent("ticket-routing")[0]["actor"] == "person" and h.list_skills()[0]["s1_share"] == 0.0


def test_server_lists_its_tools(harness):
    h = harness("billing", 0.95)
    names = {t.name for t in asyncio.run(build_server(h).list_tools())}
    assert names == {"skills", "skill", "decision", "new_skill", "decide", "record_outcome", "refit", "recent_decisions"}


def test_a_new_session_can_find_past_decisions_to_record_outcomes(harness):
    h = harness("billing", 0.95)
    _write_skill(h.skills, "ticket-routing", "Route a support ticket.", "Pick the team.", ACTIONS)
    h.decide("ticket-routing", "Ticket: charged twice.", options=["billing", "tech"], episode_id="a1")
    h.decide("ticket-routing", "Ticket: app crashes.", options=["billing", "tech"], episode_id="a2")
    h.outcome("ticket-routing", "a1", action="route", choice="billing")
    recent = {r["episode_id"]: r for r in h.recent("ticket-routing")}
    assert set(recent) == {"a1", "a2"}
    assert recent["a1"]["outcome_recorded"] and not recent["a2"]["outcome_recorded"]
    assert recent["a2"]["situation"] == "Ticket: app crashes." and recent["a2"]["action"] == "route"
    assert h.recent("nothing-yet") == []


def test_http_flag_parses_and_the_streamable_app_answers_initialize(harness):
    from starlette.testclient import TestClient
    from cascode.mcp_server import parse_http
    assert parse_http("8801") == ("127.0.0.1", 8801) and parse_http("0.0.0.0:9") == ("0.0.0.0", 9)
    with pytest.raises(ValueError):
        parse_http("nope")
    app = build_server(harness).streamable_http_app()
    hdr = {"accept": "application/json, text/event-stream", "content-type": "application/json"}
    body = {"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {
        "protocolVersion": "2025-03-26", "capabilities": {}, "clientInfo": {"name": "t", "version": "0"}}}
    with TestClient(app, base_url="http://127.0.0.1:8801") as c:
        r = c.post("/mcp", json=body, headers=hdr)
    assert r.status_code == 200 and "cascode" in r.text


def test_new_skill_rejects_reserved_action_names(harness, tmp_path):
    h = harness("route", 0.9)
    for bad in ("escalate", "finish", "next_action", "goal_reached"):
        with pytest.raises(ValueError, match="reserved"):
            _write_skill(h.skills, "bad-skill", "d", "i", [{"name": bad, "description": "x"}])
        assert not (h.skills / "bad-skill").exists()
    with pytest.raises(ValueError, match="risk"):
        _write_skill(h.skills, "bad-skill", "d", "i", [{"name": "ok", "description": "x", "risk": "nuke"}])


def _rpc(c, hdr, method, params=None, id=1):
    r = c.post("/mcp", json={"jsonrpc": "2.0", "id": id, "method": method, "params": params or {}}, headers=hdr)
    assert r.status_code == 200, r.text
    data = [line[6:] for line in r.text.splitlines() if line.startswith("data: ")]
    return json.loads(data[-1] if data else r.text)


def _client(server):
    from starlette.testclient import TestClient
    c = TestClient(server.streamable_http_app(), base_url="http://127.0.0.1:8801")
    c.__enter__()
    hdr = {"accept": "application/json, text/event-stream", "content-type": "application/json"}
    r = c.post("/mcp", json={"jsonrpc": "2.0", "id": 0, "method": "initialize", "params": {
        "protocolVersion": "2025-03-26", "capabilities": {}, "clientInfo": {"name": "t", "version": "0"}}}, headers=hdr)
    hdr = {**hdr, "mcp-session-id": r.headers["mcp-session-id"]}
    c.post("/mcp", json={"jsonrpc": "2.0", "method": "notifications/initialized"}, headers=hdr)
    return c, hdr


def test_tool_errors_carry_the_cause_without_secrets(harness):
    h = harness("route", 0.9)
    c, hdr = _client(build_server(h))
    try:
        r = _rpc(c, hdr, "tools/call", {"name": "skill", "arguments": {"name": "nope"}})["result"]
        assert r["isError"] and "no skill 'nope'" in r["content"][0]["text"]
        r = _rpc(c, hdr, "tools/call", {"name": "new_skill", "arguments": {
            "name": "x-skill", "description": "d", "instructions": "i",
            "actions": [{"name": "escalate", "description": "x"}]}})["result"]
        assert r["isError"] and "reserved action name" in r["content"][0]["text"]
    finally:
        c.__exit__(None, None, None)
    from cascode.mcp_server import error_text
    t = error_text(RuntimeError("boom\nNVIDIA key nvapi-AbCdEf123456789 and api_key=hunter2hunter2"))
    assert "nvapi-AbCd" not in t and "hunter2" not in t and "\n" not in t and t.startswith("RuntimeError: boom")


def test_views_are_declared_read_and_linked(harness):
    h = harness("route", 0.9, ScriptedSystem2([]))
    h.service  # noqa: B018
    _write_skill(h.skills, "ticket-routing", "route tickets", "Pick a team.", ACTIONS)
    h.decide("ticket-routing", "Ticket: refund.", ["billing", "tech"], episode_id="v1")
    c, hdr = _client(build_server(h))
    try:
        res = _rpc(c, hdr, "resources/list")["result"]["resources"]
        view = next(r for r in res if r["uri"] == "ui://cascode/skills")
        assert view["mimeType"] == "text/html;profile=mcp-app"
        body = _rpc(c, hdr, "resources/read", {"uri": "ui://cascode/skills"})["result"]["contents"][0]
        assert body["mimeType"] == "text/html;profile=mcp-app"
        assert body["text"].lstrip().startswith("<!doctype html>") and "tools/call" in body["text"]
        assert "http://" not in body["text"].replace("http://www.w3.org/2000/svg", "")
        tools = {t["name"]: t for t in _rpc(c, hdr, "tools/list")["result"]["tools"]}
        for n in ("skills", "skill", "decision"):
            assert tools[n]["_meta"]["ui"]["resourceUri"] == "ui://cascode/skills"
            assert tools[n]["annotations"]["readOnlyHint"]
        assert "ui" not in (tools["decide"].get("_meta") or {})
        out = json.loads(_rpc(c, hdr, "tools/call", {"name": "skills", "arguments": {}})["result"]["content"][0]["text"])
        assert out[0]["s1_share"] == 1.0 and out[0]["decisions"] == 1
        det = json.loads(_rpc(c, hdr, "tools/call", {"name": "skill", "arguments": {"name": "ticket-routing"}})
                         ["result"]["content"][0]["text"])
        rec = det["recent"][0]
        assert rec["actor"] == "s1" and rec["confidence"] is not None and rec["threshold"] is not None
        assert "label" not in json.dumps(det["recent"])
    finally:
        c.__exit__(None, None, None)


def test_the_agent_cannot_grade_its_own_decisions(harness, monkeypatch):
    """2026-12-12: record_outcome let the caller claim `oracle` or `s2_audit`, label one episode again and again, and
    refit with min_labels=1, so the agent could talk System 1 into trusting itself."""
    monkeypatch.delenv("CASCODE_CALIBRATION_KEY", raising=False)
    h = harness("billing", 0.95)
    _write_skill(h.skills, "ticket-routing", "Route a support ticket.", "Pick the team.", ACTIONS)
    h.decide("ticket-routing", "Ticket: charged twice.", options=["billing", "tech"], episode_id="g1")
    for src in ("oracle", "s2_audit", "replay"):
        with pytest.raises(ValueError, match="not the agent's"):
            h.outcome("ticket-routing", "g1", action="route", choice="billing", source=src)
    h.outcome("ticket-routing", "g1", action="route", choice="billing")
    for _ in range(3):
        with pytest.raises(ValueError, match="already recorded"):
            h.outcome("ticket-routing", "g1", action="route", choice="billing")
    with pytest.raises(ValueError):
        h.outcome("ticket-routing", "*", action="route", choice="billing")
    out = h.refit("ticket-routing")
    assert out["outcomes"]["rows"] == 1 and out["thresholds"] == {}        # 1 label: below the operator's floor
    assert not out["in_use"] and "unsigned" in out["why_not_in_use"]        # no key on the server: written, not used
    tools = {t.name: t for t in asyncio.run(build_server(h).list_tools())}
    assert "source" not in tools["record_outcome"].input_schema["properties"]
    assert set(tools["refit"].input_schema["properties"]) == {"skill"}


def test_refit_keeps_working_when_another_source_labels_the_same_skill(harness, monkeypatch):
    """2026-12-12 (analysis 4.2.8): once a line from another label source reached decisions.jsonl, refit raised "more
    than one label_source" from then on. It fits on the agent's source and counts the others as skipped."""
    monkeypatch.delenv("CASCODE_CALIBRATION_KEY", raising=False)
    h = harness("billing", 0.95)
    _write_skill(h.skills, "ticket-routing", "Route a support ticket.", "Pick the team.", ACTIONS)
    h.decide("ticket-routing", "Ticket: charged twice.", options=["billing", "tech"], episode_id="m1")
    h.outcome("ticket-routing", "m1", action="route", choice="billing")
    path = h.state / "ticket-routing" / "decisions.jsonl"
    line = json.loads(path.read_text().splitlines()[0])
    with open(path, "a") as f:
        f.write(json.dumps({**line, "id": line["id"] + "-other", "label_source": "oracle"}) + "\n")
    out = h.refit("ticket-routing")
    assert out["refit"] and out["outcomes"]["source"] == "human"
    assert out["outcomes"]["rows"] == 1 and out["outcomes"]["other_source"] == 1


def test_one_decision_shows_its_path_through_the_cascade(harness):
    """The Skills view's drill-down (Substrate S-273): steps, probabilities against the needed level, handoffs."""
    from cascode.mcp_server import decision_detail
    h = harness("billing", 0.95)
    _write_skill(h.skills, "ticket-routing", "Route a support ticket.", "Pick the team.", ACTIONS)
    h.decide("ticket-routing", "Ticket: charged twice.", options=["billing", "tech"], episode_id="d1")
    h.outcome("ticket-routing", "d1", action="route", choice="tech")
    d = decision_detail(h.state, "ticket-routing", "d1")
    assert d["status"] == "completed" and d["situation"] == "Ticket: charged twice." and d["outcome_recorded"]
    (step,) = d["steps"]
    assert step["actor"] == "s1" and step["verdict"] == "run" and step["threshold"] is not None
    probs = [q["probabilities"] for q in step["questions"] if q["probabilities"]]
    assert probs and abs(sum(probs[0].values()) - 1) < 1e-6
    text = json.dumps(d)
    assert '"label"' not in text and '"correct"' not in text     # what the person said is not in it, only that it is recorded
    with pytest.raises(ValueError, match="no decision"):
        decision_detail(h.state, "ticket-routing", "nope")
    with pytest.raises(ValueError):
        decision_detail(h.state, "ticket-routing", "../d1")


def test_a_held_decision_shows_why_it_was_handed_on(harness):
    from cascode.mcp_server import decision_detail
    h = harness("billing", 0.40, s2=ScriptedSystem2(lambda packet, md: {"mode": "nonsense"}))
    _write_skill(h.skills, "ticket-routing", "Route a support ticket.", "Pick the team.", ACTIONS)
    h.decide("ticket-routing", "Ticket: ???", options=["billing", "tech"], episode_id="h2")
    d = decision_detail(h.state, "ticket-routing", "h2")
    assert d["status"] != "completed" and d["handoffs"] and d["handoffs"][0]["reason"]
    assert not d["outcome_recorded"]
