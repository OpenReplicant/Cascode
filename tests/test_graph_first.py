"""Graph first (bindings/graph_first.py): preconditions go to a graph before the decider; what it leaves out goes on."""
import json

import httpx

from cascode.bindings.graph_first import GraphFirst
from cascode.core import RecordedDecider

QS = {"next_action": {"type": "choice", "criteria": {"cancel": "c", "look": "l"}},
      "cancel__order_id": {"type": "choice", "criteria": {"#W1": "#W1"}},
      "cancel__requires__order_ok": {"type": "noul", "instructions": "ok?"},
      "cancel__requires__confirmed": {"type": "noul", "instructions": "yes?"}}


def test_the_graph_answers_its_rules_and_the_decider_the_rest():
    asked, sent = [], []

    def s1(state, questions):
        asked.append(sorted(questions))
        out = {}
        if "next_action" in questions:
            out["next_action"] = {"type": "choice", "choice": "cancel", "confidence": 0.99}
            out["cancel__order_id"] = {"type": "choice", "choice": "#W1", "confidence": 0.99}
        for k in questions:
            if "__requires__" in k:
                out[k] = {"type": "noul", "noul": 0.97}
        return out

    def graph(request):
        body = json.loads(request.content)
        sent.append(body)
        return httpx.Response(200, json={"answers": {"cancel__requires__order_ok": {"type": "noul", "noul": 1.0}}})

    g = GraphFirst(RecordedDecider(s1), "http://g/c/m", client=httpx.Client(transport=httpx.MockTransport(graph)))
    g.facts = {"nodes": [{"id": "#W1", "type": "order", "fields": {"status": "pending"}}], "edges": []}
    d = g.decide({}, QS)
    assert d.answers["cancel__requires__order_ok"] == {"type": "noul", "noul": 1.0, "source": "graph"}
    assert d.answers["cancel__requires__confirmed"]["noul"] == 0.97            # left out by the graph: the decider
    assert sent[0]["state"]["order_id"] == "#W1" and sent[0]["state"]["facts"]["nodes"][0]["id"] == "#W1"
    assert asked == [["cancel__order_id", "next_action"], ["cancel__requires__confirmed"]]
    assert d.raw["graph"] == ["cancel__requires__order_ok"] and g.graph_answers == 1


def test_no_graph_call_when_the_choice_has_no_preconditions():
    def s1(state, questions):
        return {"next_action": {"type": "choice", "choice": "look", "confidence": 0.9}}

    def graph(request):
        raise AssertionError("the graph was called")

    g = GraphFirst(RecordedDecider(s1), "http://g/c/m", client=httpx.Client(transport=httpx.MockTransport(graph)))
    assert g.decide({}, QS).answers["next_action"]["choice"] == "look"


def test_facts_with_a_hidden_key_end_the_episode():
    from cascode.core import ActionSpace, Environment, Observation, Result
    from cascode.loop.controller import EpisodeInfo, PairController

    class Env(Environment):
        def reset(self, goal=None):
            pass

        def observe(self):
            return Observation(text="x", fields={}, candidates={})

        def execute(self, action, params):
            return Result(ok=True, text="")

        def facts(self):
            return {"nodes": [{"id": "o", "type": "order", "fields": {"goal_met": True}}], "edges": []}

    g = GraphFirst(RecordedDecider(lambda s, q: {}), "http://g", client=httpx.Client(
        transport=httpx.MockTransport(lambda r: httpx.Response(500))))
    space = ActionSpace.from_dict({"actions": {"look": {"description": "l", "risk": "read"}}})
    res = PairController(space, Env(), g).run("g", EpisodeInfo("r", "t"))
    assert res.run.reason == "contract_violation" and "graph facts" in res.run.error


def test_a_run_with_graph_answers_validates_as_c0():
    """Graph answers carry `source: graph`; the runner validates each trace against c0 Run (this crashed once)."""
    from cascode.contracts.models import Run
    from cascode.core import ActionSpace, Environment, Observation, Result
    from cascode.loop.controller import EpisodeInfo, PairController

    class Env(Environment):
        done = False

        def reset(self, goal=None):
            pass

        def observe(self):
            return Observation(text="x", fields={}, candidates={})

        def execute(self, action, params):
            return Result(ok=True, text="", terminal=True)

        def facts(self):
            return {"nodes": [{"id": "o", "type": "order", "fields": {"status": "pending"}}], "edges": []}

    def s1(state, questions):
        out = {}
        if "next_action" in questions:
            out["next_action"] = {"type": "choice", "choice": "cancel", "probabilities": {"cancel": 1.0},
                                  "confidence": 0.99}
        for k in questions:
            if "__requires__" in k:
                out[k] = {"type": "noul", "noul": 0.99}
        return out

    def graph(r):
        qs = json.loads(r.content)["questions"]
        return httpx.Response(200, json={"answers": {k: {"type": "noul", "noul": 1.0} for k in qs if "order_ok" in k}})

    g = GraphFirst(RecordedDecider(s1), "http://g", client=httpx.Client(transport=httpx.MockTransport(graph)))
    space = ActionSpace.from_dict({"actions": {
        "cancel": {"description": "c", "risk": "write",
                   "requires": {"order_ok": "pending?", "confirmed": "yes?"}}}})
    res = PairController(space, Env(), g).run("g", EpisodeInfo("r", "t"))
    d = json.loads(json.dumps(res.run.to_dict(), default=str))
    assert any(a.get("source") == "graph" for s in d["steps"] for a in (s.get("answers") or {}).values())
    Run.model_validate(d)
