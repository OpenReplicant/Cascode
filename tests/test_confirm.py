"""Confirmation as an interface (core/confirm.py): when only the confirmation precondition holds a chosen write back,
the confirmer asks in chat (the default) instead of refusing; `confirm: {via: none}` turns it off."""
import pytest

from cascode.contracts.models import Run
from cascode.core import ActionSpace, Environment, Observation, RecordedDecider, Result
from cascode.core.confirm import ChatConfirmer, from_space
from cascode.loop.controller import EpisodeInfo, PairController

ACTIONS = {"cancel_order": {"description": "Cancel the pending order", "risk": "write",
                            "requires": {"confirmed": "Has the customer said yes?", "order_ok": "Is it pending?"}},
           "respond": {"description": "Reply to the customer", "risk": "read"}}


class Env(Environment):
    def __init__(self):
        self.done, self.said_yes, self.log = [], False, []

    def reset(self, goal=None):
        pass

    def observe(self):
        return Observation(text="\n".join(self.log) or "customer: cancel my order", fields={}, candidates={})

    def execute(self, action, params):
        self.done.append((action, params))
        if action == "respond":
            self.log.append("agent: " + params.get("text", ""))
            self.log.append("customer: yes")
            self.said_yes = True
            return Result(ok=True, text="customer: yes")
        return Result(ok=True, text="cancelled", terminal=True)


def decider(env, order_ok=0.99):
    def s1(state, questions):
        out = {"next_action": {"type": "choice", "choice": "cancel_order", "probabilities": {"cancel_order": 1.0},
                               "confidence": 0.99}}
        for k in questions:
            if k.endswith("__requires__confirmed"):
                out[k] = {"type": "noul", "noul": 0.99 if env.said_yes else 0.05}
            elif k.endswith("__requires__order_ok"):
                out[k] = {"type": "noul", "noul": order_ok}
        return out
    return RecordedDecider(s1)


def test_chat_is_the_default_and_the_write_runs_after_the_yes():
    env = Env()
    space = ActionSpace.from_dict({"actions": ACTIONS})
    res = PairController(space, env, decider(env)).run("g", EpisodeInfo("r", "t"))
    assert [a for a, _ in env.done] == ["respond", "cancel_order"]
    text = env.done[0][1]["text"]
    assert "cancel the pending order" in text and "yes or no" in text
    trace = res.trace
    assert [s["verdict"] for s in trace["steps"]] == ["refused", "run", "run"]
    assert "confirm: asked in chat" in trace["steps"][0]["note"]
    assert res.run.reason == "environment_terminal"
    Run.model_validate(trace)


def test_no_confirmation_when_another_precondition_is_also_low():
    env = Env()
    space = ActionSpace.from_dict({"actions": ACTIONS})
    res = PairController(space, env, decider(env, order_ok=0.1)).run("g", EpisodeInfo("r", "t"))
    assert env.done == [] and res.run.reason == "no_confident_action"


def test_via_none_turns_it_off():
    env = Env()
    space = ActionSpace.from_dict({"actions": ACTIONS, "confirm": {"via": "none"}})
    assert from_space(space) is None
    res = PairController(space, env, decider(env)).run("g", EpisodeInfo("r", "t"))
    assert env.done == [] and res.run.reason == "no_confident_action"


def test_asked_once_per_action_and_parameters():
    c = ChatConfirmer()
    assert c.ask("cancel_order", {"order_id": "#W1"}, "Cancel the pending order") is not None
    assert c.ask("cancel_order", {"order_id": "#W1"}, "Cancel the pending order") is None
    assert c.ask("cancel_order", {"order_id": "#W2"}, "Cancel the pending order") is not None


def test_a_declared_chat_confirm_needs_a_reply_action():
    space = ActionSpace.from_dict({"actions": {"cancel_order": ACTIONS["cancel_order"]}, "confirm": {"via": "chat"}})
    with pytest.raises(ValueError):
        from_space(space)
    assert from_space(ActionSpace.from_dict({"actions": {"cancel_order": ACTIONS["cancel_order"]}})) is None
