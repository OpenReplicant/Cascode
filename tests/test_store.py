"""Store (core/store.py): MemoryStore is the reference; WireStore speaks graphboard's `/engine/<graph>/v1/<op>` contract
(shape taken from graphboard's enginewire.py, checked here by a stand-in server, not by importing it). The ledger and the
cache work the same on either."""
import json

import httpx
import pytest

from cascode.core import ExactCache, Ledger, MemoryStore, Pass, SituationRouter, StoreError, WireStore


def _server(db: MemoryStore, seen: list):
    """A stand-in for graphboard's route: the documented operations over a MemoryStore."""
    def handle(request: httpx.Request) -> httpx.Response:
        op, body = request.url.path.rsplit("/", 1)[1], json.loads(request.content)
        seen.append((request.url.path, op))
        if op == "node":
            return httpx.Response(200, json={"ok": db.put(body["id"], body.get("data", {}))})
        if op == "get":
            return httpx.Response(200, json={"ok": db.get(body["id"])})
        if op == "edge":
            return httpx.Response(200, json={"ok": db.link(body["source"], body["relation"], body["target"], body.get("fields"))})
        if op == "count":
            return httpx.Response(200, json={"ok": db.count(body["source"], body["relation"], body["target"], body["name"], body.get("by", 1))})
        if op == "neighbours":
            return httpx.Response(200, json={"ok": db.neighbours(body["id"], body.get("relation"), body.get("back", False))})
        if op == "ancestors":
            return httpx.Response(200, json={"ok": db.ancestors(body["id"], body["relation"], body.get("limit", 32))})
        if op == "vector":
            return httpx.Response(200, json={"ok": db.vector(body["id"], body["model"], body["vector"])})
        if op == "nearest":
            return httpx.Response(200, json={"ok": db.nearest(body["model"], body["vector"], body.get("k", 5))})
        return httpx.Response(400, text=f"no operation {op}")
    return handle


@pytest.fixture(params=["memory", "wire"])
def store(request):
    if request.param == "memory":
        yield MemoryStore()
        return
    seen = []
    s = WireStore("http://gb.test", "ledger", client=httpx.Client(transport=httpx.MockTransport(_server(MemoryStore(), seen))))
    s.seen = seen
    yield s


def test_the_operations_mean_the_same_on_either_store(store):
    store.put("a", {"x": 1})
    store.put("a", {"y": 2})
    assert store.get("a") == {"x": 1, "y": 2} and store.get("zz") is None
    assert (store.count("s", "tier", "cache", "right"), store.count("s", "tier", "cache", "right", 2)) == (1, 3)
    assert store.neighbours("s", "tier")[0]["fields"] == {"right": 3}
    for c, p in (("door-red", "door"), ("door", "thing")):
        store.link(c, "parent", p)
    assert store.ancestors("door-red", "parent") == [("door", 1), ("thing", 2)]
    store.vector("a", "m/1", [1, 0])
    store.vector("b", "m/1", [0, 1])
    assert [i for i, _ in store.nearest("m/1", [0.9, 0.1], 2)] == ["a", "b"]


def test_wire_store_uses_the_documented_path_and_reports_failures():
    seen = []
    s = WireStore("http://gb.test/", "ledger", client=httpx.Client(transport=httpx.MockTransport(_server(MemoryStore(), seen))))
    s.put("a", {})
    assert seen == [("/engine/ledger/v1/node", "node")]
    bad = WireStore("http://gb.test", "g", client=httpx.Client(transport=httpx.MockTransport(lambda r: httpx.Response(400, text="no"))))
    with pytest.raises(StoreError):
        bad.get("a")

    def down(request):
        raise httpx.ConnectError("refused")
    with pytest.raises(StoreError):
        WireStore("http://gb.test", "g", client=httpx.Client(transport=httpx.MockTransport(down))).get("a")


def test_a_ledger_on_a_store_counts_and_gates_like_one_in_memory(store):
    led = Ledger(store=store)
    for _ in range(40):
        led.add("lookup", "cache", True)
    r = SituationRouter({"situations": [{"name": "lookup", "when": {"field": "observation.k", "eq": 1},
                                         "tiers": [{"name": "cache", "gated": True}, "decider"], "target_error": 0.1}]}, led)
    assert led.n("lookup", "cache") == 40 and r({"observation": {"k": 1}}) == ["cache", "decider"]
    for _ in range(6):
        led.add("lookup", "cache", False)
    assert r({"observation": {"k": 1}}) == ["decider"]


def test_a_cache_on_a_store_survives_a_new_process(store):
    state, qs = {"goal": "g", "observation": {"x": 1}}, {"q": {"type": "choice", "criteria": {"a": ""}}}
    ans = {"q": {"type": "choice", "choice": "a", "confidence": 1.0, "probabilities": {"a": 1.0}}}
    ExactCache(store=store).learn(state, qs, ans, "s2")
    fresh = ExactCache(store=store)                      # another process: its own memo is empty
    assert fresh.decide(state, qs).answers["q"]["confidence"] == 0.85
    with pytest.raises(Pass):
        fresh.decide({"goal": "g", "observation": {"x": 2}}, qs)
    node = store.get(next(k for k in (["cache:" + __import__("cascode.core.tiers", fromlist=["_key"])._key(state, qs)])))
    assert node["source"] == "s2"
