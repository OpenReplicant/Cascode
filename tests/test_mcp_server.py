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

    def make(pick, p, s2=None):
        h = Harness(tmp_path / "skills", tmp_path / "state")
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


def test_decide_record_outcome_refit(harness):
    h = harness("billing", 0.95)
    _write_skill(h.skills, "ticket-routing", "Route a support ticket.", "Pick the team.", ACTIONS)
    r = h.decide("ticket-routing", "Ticket: I was charged twice this month.", options=["billing", "tech"],
                 episode_id="t1")
    assert r["status"] == "decided" and r["actor"] == "s1" and r["params"] == {"choice": "billing"}
    line = h.outcome("ticket-routing", "t1", action="route", choice="billing")
    assert line["label"] == "optimal" and line["label_source"] == "human"
    for i in range(3):
        h.decide("ticket-routing", f"Ticket {i}: refund please", options=["billing", "tech"], episode_id=f"u{i}")
        h.outcome("ticket-routing", f"u{i}", action="route", choice="tech")
    out = h.refit("ticket-routing", min_labels=2)
    assert out["refit"] and out["outcomes"]["lines"] == 4
    assert h.show("ticket-routing")["system1_right_on_outcomes"] == "1/4"


def test_held_says_ask_the_person(harness):
    h = harness("billing", 0.40, s2=ScriptedSystem2(lambda packet, md: {"mode": "nonsense"}))
    _write_skill(h.skills, "ticket-routing", "Route a support ticket.", "Pick the team.", ACTIONS)
    r = h.decide("ticket-routing", "Ticket: ???", options=["billing", "tech"], episode_id="h1")
    assert r["status"] == "held" and "Ask the person" in r["next"]


def test_server_lists_its_tools(harness):
    h = harness("billing", 0.95)
    names = {t.name for t in asyncio.run(build_server(h).list_tools())}
    assert names == {"skills", "skill", "new_skill", "decide", "record_outcome", "refit", "recent_decisions"}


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
