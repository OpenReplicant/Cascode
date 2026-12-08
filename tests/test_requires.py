"""Action preconditions (`requires`, plan §2d customer-word beliefs): asked only for the chosen action; a likely
"no" refuses the step."""
import pytest

from s1pair.core import ActionSpace
from s1pair.core.actions import ActionSpaceError
from s1pair.core.gate import Gate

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
