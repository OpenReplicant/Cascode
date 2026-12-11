"""The explicit-yes rule for the `confirmed` precondition (envs/tau2_confirm.py, bindings/graph_first.py)."""
import json

import httpx
import pytest

from cascode.bindings.graph_first import GraphFirst
from cascode.core import RecordedDecider
from cascode.envs.tau2_confirm import explicit_yes

ASK = "assistant: I will cancel order #W1234567 (reason: no longer needed). Do you confirm (yes/no)?"
CALL = 'assistant: cancel_pending_order({"order_id": "#W1234567", "reason": "no longer needed"})'


def test_plain_yes_after_a_confirmation_request():
    for said in ("yes", "Yes, please.", "yep go ahead", "Correct.", "Please proceed.", "OK, that's fine",
                 "Yes, I confirm."):
        assert explicit_yes(["user: cancel my order", ASK, f"user: {said}"]), said


def test_everything_else_is_left_to_the_decider():
    for said in ("no", "Yes, but change the reason first", "wait", "yes?", "Actually, cancel the other one",
                 "Sure, why not? Also what about my refund", "I don't think so", "hmm yes",
                 "yes " + "really " * 30):
        assert not explicit_yes(["user: cancel my order", ASK, f"user: {said}"]), said
    assert not explicit_yes(["user: cancel my order", "assistant: Your order is pending.", "user: yes"])  # not asked
    assert not explicit_yes(["user: hi", ASK, "user: yes", CALL])          # the yes was spent on the call
    assert not explicit_yes([ASK])                                          # no customer reply
    assert explicit_yes(["user: hi", ASK, 'tool: {"ok": 1}', "user: yes"])  # a tool line between does not matter


QS = {"next_action": {"type": "choice", "criteria": {"cancel": "c"}},
      "cancel__order_id": {"type": "choice", "criteria": {"#W1": "#W1"}},
      "cancel__requires__order_ok": {"type": "noul", "instructions": "ok?"},
      "cancel__requires__confirmed": {"type": "noul", "instructions": "yes?"}}


def _binding(asked):
    def s1(state, questions):
        asked.append(sorted(questions))
        out = {}
        if "next_action" in questions:
            out["next_action"] = {"type": "choice", "choice": "cancel", "confidence": 0.99}
            out["cancel__order_id"] = {"type": "choice", "choice": "#W1", "confidence": 0.99}
        out.update({k: {"type": "noul", "noul": 0.2} for k in questions if "__requires__" in k})
        return out

    def graph(request):
        return httpx.Response(200, json={"answers": {"cancel__requires__order_ok": {"type": "noul", "noul": 1.0}}})
    return GraphFirst(RecordedDecider(s1), "http://g/c/m", client=httpx.Client(transport=httpx.MockTransport(graph)))


def test_the_rule_answers_confirmed_only_when_the_customer_said_yes():
    asked = []
    g = _binding(asked)
    g.customer_yes = True
    d = g.decide({}, QS)
    assert d.answers["cancel__requires__confirmed"] == {"type": "noul", "noul": 1.0, "source": "rule"}
    assert asked == [["cancel__order_id", "next_action"]] and g.rule_answers == 1     # the decider was not asked
    asked.clear()
    g.customer_yes = False
    d = g.decide({}, QS)
    assert d.answers["cancel__requires__confirmed"]["noul"] == 0.2 and "source" not in d.answers["cancel__requires__confirmed"]


def test_the_rule_is_off_unless_asked(monkeypatch):
    pytest.importorskip("tau2")
    from cascode.envs.tau2_retail import Tau2Retail
    env = Tau2Retail(1000)
    env._turns = ["user: hi", ASK, "user: yes"]
    monkeypatch.delenv("CASCODE_TAU2_CONFIRM_RULE", raising=False)
    assert env.customer_said_yes() is False
    monkeypatch.setenv("CASCODE_TAU2_CONFIRM_RULE", "1")
    assert env.customer_said_yes() is True
