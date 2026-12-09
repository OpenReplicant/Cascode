"""Action preconditions (`requires`, plan §2d customer-word beliefs): asked only for the chosen action; a likely
"no" refuses the step."""
import pytest

from cascode.core import ActionSpace
from cascode.core.actions import ActionSpaceError
from cascode.core.gate import Gate

SPACE = {"actions": {
    "cancel": {"description": "Cancel the order.", "risk": "write",
               "requires": {"confirmed": "Has the customer explicitly said yes to cancelling?"}},
    "look": {"description": "Look.", "risk": "read"}}}


def answers(p_yes):
    return {"next_action": {"type": "choice", "choice": "cancel", "confidence": 0.99},
            "cancel__requires__confirmed": {"type": "noul", "noul": p_yes}}


def test_the_question_is_compiled_under_the_action():
    c = ActionSpace.from_dict(SPACE).compile({})
    assert c.questions["cancel__requires__confirmed"]["type"] == "noul"
    assert "cancel__requires__confirmed" in c.s1_questions


@pytest.mark.parametrize("p_yes,kind", [(0.99, "run"), (0.5, "refused"), (0.02, "refused")])
def test_a_likely_no_refuses(p_yes, kind):
    space = ActionSpace.from_dict(SPACE)
    v = Gate({"read": 0.5, "write": 0.9, "destructive": 0.95}).judge(answers(p_yes), space.compile({}), space)
    assert v.kind == kind and v.judgments["cancel__requires__confirmed"] == p_yes


def test_requires_must_be_questions():
    with pytest.raises(ActionSpaceError, match="requires"):
        ActionSpace.from_dict({"actions": {"a": {"description": "x", "requires": {"c": ""}}}})
    assert ActionSpace.from_dict(SPACE).to_dict()["actions"]["cancel"]["requires"]


def test_requires_survive_loading_a_skill():
    """The τ² skill's preconditions reach the action space a run uses (they were dropped by the loader once)."""
    from pathlib import Path
    from cascode.skill.loader import load
    skill = load(Path(__file__).resolve().parents[1] / "skills" / "tau2-retail")
    space = skill.config.space()
    assert set(space.actions["cancel_pending_order"].requires) == {"confirmed", "order_ok"}
    assert "cancel_pending_order__requires__order_ok" in space.compile({"order_id": ["#W1"]}).s1_questions


def test_system2_is_told_requires_keys_are_not_params():
    """`<action>__requires__<name>` read as a param `requires__<name>` once (s2_invalid); the prompt says otherwise."""
    from cascode.s2.client import SYSTEM
    assert "__requires__" in SYSTEM and "not parameters" in SYSTEM


def test_requires_sent_back_as_params_is_invalid():
    from cascode.loop.controller import PairController
    space = ActionSpace.from_dict(SPACE)
    ctl = PairController.__new__(PairController)
    ctl.space, ctl.arm, ctl.agent_stops = space, "pair_step", False
    why = ctl._s2_problem({"mode": "step", "action": "cancel", "params": {"requires__confirmed": "yes"}},
                          space.compile({}))
    assert "unknown params" in why
