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


from cascode.core.tiers import _key


def _embed(state):
    return state["v"]


def _q(*crit):
    return {"type": {"type": "choice", "criteria": {c: "" for c in crit}}}


def _ans(choice, confidence=0.99):
    return {"type": {"type": "choice", "choice": choice, "confidence": confidence}}


def test_nearest_case_answers_when_close_cases_agree_and_passes_otherwise(store):
    from cascode.core import NearestCase
    t = NearestCase(store, _embed, k=3, agree=2, min_similarity=0.95)
    for i, v in enumerate(([1, 0.00], [1, 0.02], [1, 0.03])):
        t.learn({"goal": "g", "v": v, "observation": {"i": i}}, _q("a", "b"), _ans("a"), "s2")
    t.learn({"goal": "g", "v": [0, 1], "observation": {"i": 9}}, _q("a", "b"), _ans("b"), "s2")
    d = t.decide({"goal": "g", "v": [1, 0.01]}, _q("a", "b"))
    assert d.answers["type"]["choice"] == "a" and d.answers["type"]["confidence"] == 0.85 and d.request_id == "knn"
    with pytest.raises(Pass):
        t.decide({"goal": "g", "v": [0.7, 0.7]}, _q("a", "b"))          # too far from anything
    with pytest.raises(Pass):
        t.decide({"goal": "g", "v": [1, 0.01]}, _q("a", "c"))           # near, but other questions were asked there


def test_nearest_case_passes_on_disagreement_and_never_learns_from_system1(store):
    from cascode.core import NearestCase
    t = NearestCase(store, _embed, k=2, agree=2, min_similarity=0.9)
    t.learn({"goal": "g", "v": [1, 0], "observation": {"i": 1}}, _q("a", "b"), _ans("a"), "s2")
    t.learn({"goal": "g", "v": [1, 0.01], "observation": {"i": 2}}, _q("a", "b"), _ans("b"), "person")
    t.learn({"goal": "g", "v": [1, 0.02], "observation": {"i": 3}}, _q("a", "b"), _ans("a"), "s1")      # ignored
    with pytest.raises(Pass):
        t.decide({"goal": "g", "v": [1, 0.005]}, _q("a", "b"))
    assert t.store.get(f"case:{_key({'goal': 'g', 'observation': {'i': 3}}, _q('a', 'b'))}") is None


def test_abstain_answers_with_no_confidence_so_the_gate_refuses():
    from cascode.core import Abstain
    d = Abstain().decide({}, _q("a", "b"))
    assert d.answers["type"]["confidence"] == 0.0 and d.answers["type"]["choice"] == "a" and d.request_id == "abstain"


def test_a_cache_miss_takes_no_room_and_another_writer_can_still_teach_the_key(store):
    """Analysis 2026-12-12 §4.2.7: a miss read through to the store was memoised (as None), so every new state a
    long-running service saw added an entry, hit or not. A miss is no longer memoised; a key taught later still hits."""
    state, qs = {"goal": "g", "observation": {"x": 1}}, {"q": {"type": "choice", "criteria": {"a": ""}}}
    ans = {"q": {"type": "choice", "choice": "a", "confidence": 1.0, "probabilities": {"a": 1.0}}}
    reader = ExactCache(store=store)
    for i in range(50):
        with pytest.raises(Pass):
            reader.decide({"goal": "g", "observation": {"x": 100 + i}}, qs)
    assert len(reader.store) == 0
    with pytest.raises(Pass):
        reader.decide(state, qs)
    ExactCache(store=store).learn(state, qs, ans, "s2")
    assert reader.decide(state, qs).answers["q"]["choice"] == "a" and len(reader.store) == 1


def test_the_cache_and_the_memory_store_can_be_bounded_and_are_not_by_default():
    qs = {"q": {"type": "choice", "criteria": {"a": ""}}}
    ans = {"q": {"type": "choice", "choice": "a", "confidence": 1.0}}
    st = [{"goal": "g", "observation": {"x": i}} for i in range(4)]
    c = ExactCache(max_entries=2)
    for s in st[:3]:
        c.learn(s, qs, ans, "s2")
    c.decide(st[1], qs)                                 # used: the newest now
    c.learn(st[3], qs, ans, "s2")                       # st[2] is the least recently used
    assert len(c.store) == 2 and c.decide(st[1], qs) and c.decide(st[3], qs)
    for s in st[:3]:
        if s is not st[1]:
            with pytest.raises(Pass):
                c.decide(s, qs)
    unbounded = ExactCache()
    for i in range(500):
        unbounded.learn({"goal": "g", "observation": {"x": i}}, qs, ans, "s2")
    assert len(unbounded.store) == 500
    m = MemoryStore(max_vectors=2)
    for i in range(3):
        m.put(f"case:{i}", {"i": i})
        m.vector(f"case:{i}", "knn", [1.0, float(i)])
    m.put("other", {"kept": True})
    assert set(m.vectors["knn"]) == {"case:1", "case:2"} and m.get("case:0") is None and m.get("other")
    m.vector("case:1", "knn", [1.0, 1.0])               # re-taught: the newest
    m.put("case:3", {})
    m.vector("case:3", "knn", [1.0, 3.0])
    assert set(m.vectors["knn"]) == {"case:1", "case:3"} and [i for i, _ in m.nearest("knn", [1.0, 1.0], 5)][0] == "case:1"
    assert MemoryStore().max_vectors is None
