"""The τ² belief state (plan §2d step 2): certain facts from tool results, read from the public transcript only."""
import json

from cascode.envs.tau2_belief import BeliefState

ORDER = {"order_id": "#W4776164", "user_id": "yusuf_rossi_9620", "status": "delivered",
         "items": [{"name": "T-Shirt", "product_id": "9523456873", "item_id": "8349118980",
                    "options": {"color": "blue", "size": "S"}}],
         "payment_history": [{"payment_method_id": "credit_card_9513926"}]}
TURNS = [
    "user: Hi, I want to exchange a shirt from order #W4776164, and maybe #W1111111 too.",
    'assistant: find_user_id_by_name_zip({"first_name": "Yusuf", "last_name": "Rossi", "zip": "19122"})',
    "tool: yusuf_rossi_9620",
    'assistant: get_order_details({"order_id": "#W4776164"})',
    "tool: " + json.dumps(ORDER),
    'assistant: get_product_details({"product_id": "9523456873"})',
    "tool: " + json.dumps({"product_id": "9523456873", "variants": {"1": {"available": True}, "2": {"available": False}}}),
    'assistant: get_order_details({"order_id": "#W9999999"})',
    "tool: Error: order not found",
]


def test_facts_from_tool_results():
    v = BeliefState.from_turns(TURNS).view()
    assert v["identity"] == "verified: yusuf_rossi_9620"
    assert v["orders"]["#W4776164"].startswith("delivered; items 8349118980=T-Shirt blue/S; paid credit_card_9513926")
    assert v["products"] == {"9523456873": "1 available variants"}
    assert v["to_look_up"] == ["#W1111111"]          # named, not known; #W9999999 failed (a retry teaches nothing)
    assert 'get_order_details({"order_id": "#W4776164"})' in v["answered"]


def test_a_write_result_updates_the_order():
    done = dict(ORDER, status="exchange requested")
    turns = TURNS + ['assistant: exchange_delivered_order_items({"order_id": "#W4776164"})', "tool: " + json.dumps(done)]
    assert BeliefState.from_turns(turns).view()["orders"]["#W4776164"].startswith("exchange requested")


def test_nothing_before_any_lookup():
    v = BeliefState.from_turns(["user: hello"]).view()
    assert v["identity"] == "unknown" and v["orders"] == {} and v["to_look_up"] == []


def test_the_chooser_looks_up_what_the_writes_need_and_nothing_twice():
    b = BeliefState.from_turns(TURNS)
    assert b.best()[:2] == ("get_order_details", {"order_id": "#W1111111"})     # named by the customer, unknown
    assert [g[1] for g in b.gains()] == ["get_order_details", "get_user_details"]
    assert BeliefState.from_turns(["user: my order is #W1111111"]).gains() == []  # identity first (τ² policy)


def test_the_rule_tier_runs_the_proposed_read_without_asking_system_1():
    from cascode.core import ActionSpace, Environment, Observation, RecordedDecider, Result
    from cascode.loop.controller import EpisodeInfo, PairController

    space = ActionSpace.from_dict({"actions": {
        "get_order_details": {"description": "look", "risk": "read", "params": {"order_id": {"from": "order_id"}}},
        "cancel": {"description": "cancel", "risk": "destructive"}}})

    class Env(Environment):
        def reset(self, goal=None):
            self.done = []

        def observe(self):
            return Observation(text="x", fields={}, candidates={"order_id": ["#W1"]}, terminal=len(self.done) >= 2)

        def execute(self, action, params):
            self.done.append((action, params))
            return Result(ok=True, text="ok")

        def propose(self):
            return None if self.done else ("get_order_details", {"order_id": "#W1"}, "unknown order")

    asked = []

    def s1(state, questions):
        asked.append(1)
        return {"next_action": {"type": "choice", "choice": "cancel", "confidence": 0.99,
                                "probabilities": {"cancel": 0.99}}}

    env = Env()
    res = PairController(space, env, RecordedDecider(s1), stop_on_repeat=False).run("g", EpisodeInfo("r", "t"))
    assert env.done[0] == ("get_order_details", {"order_id": "#W1"}) and len(asked) == 1
    assert res.trace["steps"][0]["actor"] == "rule" and "rule: unknown order" in res.trace["steps"][0]["note"]


def test_precondition_answers_persist_and_age(monkeypatch):
    import pytest
    pytest.importorskip("tau2")
    from cascode.envs.tau2_retail import Tau2Retail
    monkeypatch.setenv("CASCODE_TAU2_USER_MOCK", "Hi, I need help with order #W2378156.")
    monkeypatch.setenv("CASCODE_TAU2_BELIEF", "1")
    env = Tau2Retail(1000)
    env.reset()
    env.remember({"cancel_pending_order__requires__confirmed": 0.12})
    c = env.observe().fields["belief"]["customer"]
    assert c == {"confirmed: cancel_pending_order": {"p_yes": 0.12, "about": "the latest customer message"}}
    env.execute("respond", {"text": "Shall I cancel it?"})                 # the customer answers
    assert "earlier" in env.observe().fields["belief"]["customer"]["confirmed: cancel_pending_order"]["about"]
