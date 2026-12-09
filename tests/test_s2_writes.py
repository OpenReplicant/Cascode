"""Parameters System 2 writes (`author: s2`, s1-specs/tau2-retail.md): System 1 is never asked them; choosing their
action routes the step to System 2, whose text is checked for type and length only."""
import pytest

from cascode.contracts import HandoffPacket, Run
from cascode.core import ActionSpace, Environment, Observation, RecordedDecider, Result
from cascode.core.actions import ActionSpaceError
from cascode.experiment.policies import _fill, choice_answer
from cascode.loop.controller import EpisodeInfo, PairController
from cascode.s2.client import ScriptedSystem2

SPACE = {"actions": {
    "respond": {"description": "Reply to the customer.", "risk": "read",
                "params": {"text": {"author": "s2", "max_chars": 200, "instructions": "Your reply."}}},
    "lookup": {"description": "Look up the order.", "risk": "read"}}}


class Chat(Environment):
    def __init__(self):
        self.said: list[str] = []
        self.looked = False

    def reset(self, goal=None):
        self.said, self.looked = [], False

    def observe(self):
        return Observation(text=f"looked={self.looked} said={len(self.said)}", fields={"turns": len(self.said)},
                           candidates={}, terminal=len(self.said) >= 1)

    def execute(self, action, params):
        if action == "respond":
            self.said.append(params["text"])
        else:
            self.looked = True
        return Result(ok=True, text=action)


def always(action):
    def policy(state, questions):
        assert all(q["type"] != "text" for q in questions.values()), "System 1 was asked a text question"
        return _fill(questions, {"next_action": choice_answer(questions["next_action"]["criteria"], action, 0.99)})
    return policy


def test_free_text_still_refused_unless_system_2_writes_it():
    with pytest.raises(ActionSpaceError, match="free text"):
        ActionSpace.from_dict({"actions": {"say": {"description": "x", "params": {"text": {}}}}})
    space = ActionSpace.from_dict(SPACE)
    assert space.actions["respond"].s2_writes and not space.actions["lookup"].s2_writes
    c = space.compile({})
    assert "respond" in c.feasible
    assert c.questions["respond__text"] == {"type": "text", "instructions": "Your reply.", "max_chars": 200}
    assert "respond__text" not in c.s1_questions


def test_s1_only_ends_with_s2_writes():
    space = ActionSpace.from_dict(SPACE)
    res = PairController(space, Chat(), RecordedDecider(always("respond"))).run("help", EpisodeInfo("r", "chat"))
    assert (res.run.status, res.run.reason) == ("incomplete", "s2_writes")
    HandoffPacket.model_validate(res.run.handoff)
    Run.model_validate(res.trace)


def test_pair_routes_the_step_and_system_2_writes_the_text():
    space = ActionSpace.from_dict(SPACE)
    env = Chat()
    s2 = ScriptedSystem2(lambda p, md: {"mode": "step", "action": "respond", "params": {"text": "Hello, how can I help?"},
                                        "why": "greet"})
    res = PairController(space, env, RecordedDecider(always("respond")), arm="pair_step", system2=s2) \
        .run("help", EpisodeInfo("r", "chat"))
    assert env.said == ["Hello, how can I help?"] and res.run.reason == "environment_terminal"
    assert [h["reason"] for h in res.trace["handoffs"]] == ["s2_writes"]
    assert s2.prompts[0][0]["questions"]["respond__text"]["type"] == "text"
    Run.model_validate(res.trace)


@pytest.mark.parametrize("text", ["", "x" * 201, 7])
def test_bad_text_from_system_2_is_invalid(text):
    space = ActionSpace.from_dict(SPACE)
    env = Chat()
    s2 = ScriptedSystem2(lambda p, md: {"mode": "step", "action": "respond", "params": {"text": text}, "why": ""})
    res = PairController(space, env, RecordedDecider(always("respond")), arm="pair_step", system2=s2) \
        .run("help", EpisodeInfo("r", "chat"))
    assert res.run.reason == "s2_invalid" and env.said == []


def test_system_2_replies_with_question_keys_or_raw_newlines_are_read():
    from cascode.bindings.chat_decision import _extract_json
    from cascode.s2.client import finish_response
    d = _extract_json('{"mode": "step", "action": "respond", "params": {"respond__text": "Hi.\nBye."}, "why": ""}')
    out = finish_response(d, {"handoff_id": "h"}, usage={}, model="m", latency_ms=1)
    assert out["params"] == {"text": "Hi.\nBye."}


def test_two_objects_in_a_reply_read_the_first():
    from cascode.bindings.chat_decision import _extract_json
    assert _extract_json('{"mode": "step", "action": "a"}\n{"mode": "stop"}') == {"mode": "step", "action": "a"}


def test_text_system_2_writes_does_not_use_up_the_handoff_budget():
    space = ActionSpace.from_dict(SPACE)

    class Long(Chat):
        def observe(self):
            return Observation(text=f"said={len(self.said)}", fields={"turns": len(self.said)}, candidates={},
                               terminal=len(self.said) >= 5)

    env = Long()
    s2 = ScriptedSystem2(lambda p, md: {"mode": "step", "action": "respond", "params": {"text": "ok"}, "why": ""})
    res = PairController(space, env, RecordedDecider(always("respond")), arm="pair_step", system2=s2,
                         max_handoffs=2).run("help", EpisodeInfo("r", "chat"))
    assert res.run.reason == "environment_terminal" and len(env.said) == 5


def test_system_1_keeps_the_latest_turns_and_system_2_sees_them_all():
    from cascode.core import StateEncoder
    obs = Observation(text="first turn " + "x" * 5000 + " latest turn", fields={}, candidates={})
    s1 = StateEncoder(budget_tokens=300, history_steps=0, keep="tail", summary_max=500).encode("g", obs, [])
    assert s1.state["observation"]["summary"].endswith("latest turn") and "first turn" not in s1.state["observation"]["summary"]
    s2 = StateEncoder(budget_tokens=24000, keep="tail").encode("g", obs, [])
    assert "first turn" in s2.state["observation"]["summary"]


def test_an_error_after_a_system_1_action_hands_the_next_step_to_system_2():
    space = ActionSpace.from_dict(SPACE)

    class Failing(Chat):
        def execute(self, action, params):
            if action == "lookup":
                return Result(ok=False, text="Error: not found")
            return super().execute(action, params)

    env = Failing()
    s2 = ScriptedSystem2(lambda p, md: {"mode": "step", "action": "respond", "params": {"text": "Sorry."}, "why": ""})
    res = PairController(space, env, RecordedDecider(always("lookup")), arm="pair_step", system2=s2) \
        .run("help", EpisodeInfo("r", "chat"))
    assert [h["reason"] for h in res.trace["handoffs"]] == ["surprise"] and env.said == ["Sorry."]
    Run.model_validate(res.trace)
