"""s1pair.core reproduces upstream SystemOneHarness e45a20d exactly (s1-specs/modules.md §0).

Golden files in tests/fixtures/parity/ were written by scripts/parity/make_golden.py from upstream,
before the switch. These tests rebuild the same inputs and compare. A deliberate departure from
upstream (modules.md §9) changes a golden file in the same commit and says so in modules.md Changes.
"""
import json
import random
from pathlib import Path

import httpx
import pytest

import parity_inputs as pi
from s1pair.core import ActionSpace, Gate, Observation, StateEncoder
from s1pair.core.decider import WireDecider
from s1pair.core.trace import Run, Step

G = Path(__file__).parent / "fixtures" / "parity"


def _load(name):
    return json.loads((G / name).read_text())


def _norm(x):
    return json.loads(json.dumps(x, sort_keys=True, default=str))


def test_compile_matches_upstream():
    golden = _load("compile.json")
    got = []
    for name, sd in pi.spaces().items():
        space = ActionSpace.from_dict(sd)
        for i, cands in enumerate(pi.candidate_sets()):
            c = space.compile(cands, disabled=pi.disabled_for(i))
            got.append({"space": name, "i": i, "out": {"questions": c.questions, "param_keys": c.param_keys,
                        "stated_keys": c.stated_keys, "feasible": c.feasible, "omitted": c.omitted,
                        "truncated": c.truncated}, "to_dict": space.to_dict()})
    assert len(got) == len(golden)
    for g, w in zip(_norm(got), golden):
        assert g == w, (w["space"], w["i"])


def test_question_key_order_matches_upstream():
    # the decision wire sends questions as JSON in dict order; order is part of what the model reads
    golden = _load("compile.json")
    for name, sd in pi.spaces().items():
        space = ActionSpace.from_dict(sd)
        for i, cands in enumerate(pi.candidate_sets()):
            w = next(x for x in golden if x["space"] == name and x["i"] == i)
            q = space.compile(cands, disabled=pi.disabled_for(i)).questions
            assert json.dumps(q) == json.dumps(w["out"]["questions"]), (name, i)   # byte-identical, order included


def test_gate_matches_upstream():
    golden = _load("gate.json")
    rng = random.Random(7)
    k = 0
    for name, sd in pi.spaces().items():
        space = ActionSpace.from_dict(sd)
        for i, cands in enumerate(pi.candidate_sets()):
            c = space.compile(cands, disabled=pi.disabled_for(i))
            for j in range(3):
                answers = pi.random_answers(c.questions, rng)
                w = golden[k]
                k += 1
                assert _norm(answers) == w["answers"]
                assert _norm(Gate(space.gate).judge(answers, c, space).__dict__) == w["out"], (name, i, j)
    assert k == len(golden)


def test_encoder_matches_upstream():
    golden = _load("encoder.json")
    for k, (goal, obs, steps, mem, budget, hist) in enumerate(pi.encoder_cases()):
        e = StateEncoder(budget_tokens=budget, history_steps=hist, instructions="Be careful.")
        r = e.encode(goal, Observation(**obs), [Step(**s) for s in steps], mem, "task text" if k % 2 else "")
        assert _norm({"k": k, "state": r.state, "tokens": r.tokens, "truncations": r.truncations}) == golden[k], k
        assert list(r.state) == list(golden[k]["state"])
        assert list(r.state["observation"]) == list(golden[k]["state"]["observation"])


def test_trace_matches_upstream():
    golden = _load("trace.json")
    for k, (kw, steps) in enumerate(pi.run_cases()):
        run = Run(**kw)
        run.steps = [Step(**s) for s in steps]
        assert _norm({"k": k, "out": run.to_dict(), "lines": [s.line() for s in run.steps]}) == golden[k], k


def test_order_desk_world_matches_upstream():
    golden = _load("order_desk_walks.json")
    walks = pi.order_desk_walks()
    for w in walks:
        assert pi.digest(w) == golden["sha256"][str(w["seed"])], w["seed"]
    assert _norm(walks[:10]) == golden["full"]


def test_wire_body_and_reply_parsing():
    seen = {}

    def handler(request):
        seen["body"] = json.loads(request.content)
        seen["auth"] = request.headers["authorization"]
        return httpx.Response(200, json={"answers": {"next_action": {"choice": "pack"}}, "usage": {"input_tokens": 7},
                                         "model": "served", "id": "req-1"})

    d = WireDecider("http://decider.test", "/v1/systemone", "k", "m")
    d._client = httpx.Client(transport=httpx.MockTransport(handler))
    out = d.decide({"goal": "g"}, {"next_action": {"type": "choice"}})
    assert seen["body"] == {"model": "m", "state": {"goal": "g"}, "questions": {"next_action": {"type": "choice"}}}
    assert seen["auth"] == "Bearer k"
    assert (out.answers, out.usage, out.model, out.request_id) == (
        {"next_action": {"choice": "pack"}}, {"input_tokens": 7, "output_tokens": 0}, "served", "req-1")


def test_wire_side_by_side_with_upstream_when_installed():
    up = pytest.importorskip("systemone_harness.provider")
    bodies = []

    def handler(request):
        bodies.append(request.content)
        return httpx.Response(200, json={"answers": {}})

    a = up.DecisionProvider("http://decider.test", "/v1/systemone", "k", "m")
    b = WireDecider("http://decider.test", "/v1/systemone", "k", "m")
    for p in (a, b):
        p._client = httpx.Client(transport=httpx.MockTransport(handler))
        p.decide({"goal": "g", "observation": {"summary": "é"}}, {"q": {"type": "noul"}})
    assert bodies[0] == bodies[1]
