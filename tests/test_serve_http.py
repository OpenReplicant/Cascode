"""The decision service's HTTP edge (analysis 2026-12-12 §4.2.11): a token off loopback, and decide off the event loop.
Requests go straight through the ASGI app, so these need no client library."""
import json

import pytest

from cascode.core import RecordedDecider
from cascode.serve import DecisionService, app

from test_serve import SPAN, answer, make  # noqa: F401  (make is the fixture)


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
