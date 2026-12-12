"""The decision service (plan §7c), offline: recorded System 1 answers, a scripted System 2, the doclabel sample."""
import json

import pytest

from cascode.core import RecordedDecider
from cascode.s2.client import ScriptedSystem2
from cascode.serve import DecisionService, RequestError, app

SPAN = {"doc_id": "d1", "line_no": 0, "line": "The clerk receives the order form.", "start": 4, "end": 9}


def answer(choice, p):
    def policy(state, questions):
        out = {}
        for k, q in questions.items():
            crit = list(q.get("criteria") or {})
            pick = choice if choice in crit else ("set_type" if "set_type" in crit else crit[0])
            probs = {c: (p if c == pick else (1 - p) / max(len(crit) - 1, 1)) for c in crit}
            n = len(crit)
            out[k] = {"type": "choice", "choice": pick, "probabilities": probs,
                      "confidence": max(0.0, (p - 1 / n) / (1 - 1 / n)) if n > 1 else 1.0}
        return out
    return policy


@pytest.fixture
def make(tmp_path):
    made = []

    def _make(p, arm="s1_only", s2=None):
        svc = DecisionService("skills/doclabel", tmp_path / f"out{len(made)}", provider=RecordedDecider(answer("actor", p)),
                              system2=s2, arm=arm, model_id="recorded/test", calibration=None)
        made.append(svc)
        return svc
    yield _make
    for s in made:
        s.close()


def test_a_confident_answer_is_decided_and_never_executed(make):
    svc = make(0.97)
    r = svc.decide({"episode_id": "e1", "span": SPAN, "group": "d1", "situation": "chunk/nsubj"})
    assert r["status"] == "decided" and r["actor"] == "s1" and r["action"] == "set_type"
    assert r["params"] == {"type": "actor"} and r["risk"] == "write" and r["confidence"] > 0.7
    trace = json.loads((svc.out / "traces" / "serve-doclabel-e1.json").read_text())
    assert trace["serve"]["situation"] == "chunk/nsubj"


def test_an_unsure_answer_is_held_with_a_handoff_packet(make):
    svc = make(0.40)
    r = svc.decide({"episode_id": "e2", "span": SPAN})
    assert r["status"] == "held" and r["actor"] is None and r["handoff"]["reason"] == "no_confident_action"
    assert r["action"] == "set_type"         # System 1's own (refused) answer is reported, for the person


def test_pair_step_asks_system2_when_system1_is_unsure(make):
    s2 = ScriptedSystem2(lambda packet, md: {"mode": "step", "action": "set_type", "params": {"type": "data"}, "why": "w"})
    svc = make(0.40, arm="pair_step", s2=s2)
    r = svc.decide({"episode_id": "e3", "span": SPAN})
    assert r["status"] == "decided" and r["actor"] == "s2" and r["params"] == {"type": "data"}
    assert len(s2.prompts) == 1


def test_outcome_labels_system1s_own_answer_for_the_next_fit(make):
    svc = make(0.40)
    svc.decide({"episode_id": "e4", "span": SPAN, "group": "d1"})
    line = svc.outcome({"episode_id": "e4", "label_source": "human",
                        "correct": {"action": "set_type", "params": {"type": "actor"}}})
    assert line["label"] == "optimal" and line["group"] == "d1" and line["risk"] == "write"
    line = svc.outcome({"episode_id": "e4", "label_source": "human", "label": "wrong"})
    rows = [json.loads(x) for x in (svc.out / "decisions.jsonl").read_text().splitlines()]
    assert [r["label"] for r in rows] == ["optimal", "wrong"]
    from cascode.calibration import decisions_from_file
    fit_rows, counts = decisions_from_file(svc.out / "decisions.jsonl")
    assert len(fit_rows) == 2


def test_bad_requests_are_refused_without_deciding(make):
    svc = make(0.97)
    with pytest.raises(RequestError):
        svc.decide({"span": dict(SPAN, start=40, end=50)})
    with pytest.raises(RequestError):
        svc.decide({"raw": "not an object"})
    with pytest.raises(RequestError):
        svc.decide({"raw": {}, "observation": "not an object"})
    with pytest.raises(RequestError):
        svc.outcome({"episode_id": "nope", "label_source": "human", "label": "wrong"})
    with pytest.raises(RequestError):
        svc.decide({"episode_id": "../etc", "span": SPAN})
    assert svc.counts == {"decided": 0, "held": 0}


def test_http_routes(make):
    from starlette.testclient import TestClient
    svc = make(0.97)
    c = TestClient(app(svc))
    assert c.get("/health").json()["skill"] == "doclabel"
    r = c.post("/v1/s1/decide", json={"episode_id": "h1", "span": SPAN})
    assert r.status_code == 200 and r.json()["status"] == "decided"
    assert c.post("/v1/s1/decide", content=b"not json").status_code == 400
    assert c.post("/v1/s1/outcome", json={"episode_id": "h1", "label_source": "human", "label": "optimal"}).status_code == 200


def test_a_rephrase_is_not_a_thumbs_down(make):
    svc = make(0.40)
    svc.decide({"episode_id": "e5", "span": SPAN})
    assert svc.outcome({"episode_id": "e5", "label_source": "human", "feedback": "thumbs_down"})["label"] == "wrong"
    assert svc.outcome({"episode_id": "e5", "label_source": "human", "feedback": "accept"})["label"] == "optimal"
    for kind in ("rephrase", "retry", "silent", "nonsense"):
        with pytest.raises(RequestError):
            svc.outcome({"episode_id": "e5", "label_source": "human", "feedback": kind})
    assert len((svc.out / "decisions.jsonl").read_text().splitlines()) == 2


# ------------------------------------------------------------------ the HTTP edge (analysis 2026-12-12 §4.2.11)

def _asgi(application, method, path, body=None, headers=()):
    """One request straight through the ASGI app (no client library): (status, JSON body)."""
    import asyncio
    return asyncio.run(_asgi_async(application, method, path, body, headers))


async def _asgi_async(application, method, path, body=None, headers=()):
    data = json.dumps(body).encode() if body is not None else b""
    scope = {"type": "http", "asgi": {"version": "3.0"}, "http_version": "1.1", "method": method, "path": path,
             "raw_path": path.encode(), "query_string": b"", "scheme": "http", "server": ("127.0.0.1", 8095),
             "client": ("127.0.0.1", 50000), "root_path": "",
             "headers": [(b"content-type", b"application/json"), *((k.encode(), v.encode()) for k, v in headers)]}
    sent, out = False, {"body": b""}

    async def receive():
        nonlocal sent
        if sent:
            import asyncio
            await asyncio.sleep(3600)
        sent = True
        return {"type": "http.request", "body": data, "more_body": False}

    async def send(msg):
        if msg["type"] == "http.response.start":
            out["status"] = msg["status"]
        elif msg["type"] == "http.response.body":
            out["body"] += msg.get("body", b"")
    await application(scope, receive, send)
    return out["status"], json.loads(out["body"] or b"null")


def test_off_loopback_the_service_needs_a_token_and_checks_it(make, monkeypatch):
    from cascode import cli
    from cascode.serve import check_bind, is_loopback
    assert is_loopback("127.0.0.1") and is_loopback("::1") and is_loopback("localhost") and is_loopback("127.0.0.2")
    assert not is_loopback("0.0.0.0") and not is_loopback("192.168.1.5") and not is_loopback("example.org")
    check_bind("127.0.0.1", None)
    check_bind("0.0.0.0", "t0ken")
    with pytest.raises(ValueError, match="CASCODE_SERVE_TOKEN"):
        check_bind("0.0.0.0", None)
    monkeypatch.delenv("CASCODE_SERVE_TOKEN", raising=False)
    assert cli.main(["serve", "--skill", "skills/doclabel", "--host", "0.0.0.0", "--arm", "s1_only"]) == 2
    svc = make(0.97)
    a = app(svc, token="t0ken")
    assert _asgi(a, "GET", "/health")[0] == 200                                   # open: says nothing secret
    assert _asgi(a, "POST", "/v1/s1/decide", {"episode_id": "a1", "span": SPAN})[0] == 401
    assert _asgi(a, "POST", "/v1/s1/decide", {"episode_id": "a1", "span": SPAN},
                 [("authorization", "Bearer wrong")])[0] == 401
    assert _asgi(a, "POST", "/v1/s1/outcome", {"episode_id": "a1", "label_source": "human", "label": "wrong"})[0] == 401
    assert svc.counts == {"decided": 0, "held": 0}
    status, r = _asgi(a, "POST", "/v1/s1/decide", {"episode_id": "a1", "span": SPAN}, [("authorization", "Bearer t0ken")])
    assert status == 200 and r["status"] == "decided"
    assert _asgi(app(svc), "POST", "/v1/s1/decide", {"episode_id": "a2", "span": SPAN})[0] == 200   # no token: as before


def test_a_slow_decision_does_not_block_health(tmp_path):
    """The synchronous decide ran inside the async handler, so /health (and every other request) waited for it."""
    import asyncio
    import threading
    import time as _time
    release = threading.Event()

    def slow(state, questions):
        release.wait(5)
        return answer("actor", 0.97)(state, questions)
    svc = DecisionService("skills/doclabel", tmp_path / "out", provider=RecordedDecider(slow), arm="s1_only",
                          model_id="recorded/test", calibration=None)
    a = app(svc)

    async def both():
        decide = asyncio.create_task(_asgi_async(a, "POST", "/v1/s1/decide", {"episode_id": "slow", "span": SPAN}))
        await asyncio.sleep(0.05)
        t0 = _time.monotonic()
        health = await asyncio.wait_for(_asgi_async(a, "GET", "/health"), 2)
        waited = _time.monotonic() - t0
        assert not decide.done()                                                  # the decision is still running
        release.set()
        return health, waited, await decide
    try:
        (hs, h), waited, (ds, d) = asyncio.run(both())
    finally:
        release.set()
        svc.close()
    assert hs == 200 and h["ok"] and waited < 1 and ds == 200 and d["status"] == "decided"
