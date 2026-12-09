"""What a person's reaction says about a decision (2026-12-09): a feedback kind becomes a label, or none.

A rephrase or a retry is not a thumbs-down: the person changed the question, they did not judge the answer. Acting on a
decision without saying anything (silence) is not a judgment either. Only an explicit accept, reject or correction labels,
and a label from these has `label_source: human`. Nothing here takes a reward or reads the environment.
"""
from __future__ import annotations

# kind -> label; None: the reaction carries no judgment of the answer and no label is written
FEEDBACK = {
    "accept": "optimal", "thumbs_up": "optimal", "confirm": "optimal",
    "reject": "wrong", "thumbs_down": "wrong", "undo": "wrong",
    "rephrase": None, "retry": None, "ignore": None, "silent": None,
}


def label_for(kind: str) -> str | None:
    """The label a feedback kind gives (`optimal` or `wrong`), or None for a reaction that judges nothing."""
    if kind not in FEEDBACK:
        raise ValueError(f"feedback must be one of {sorted(FEEDBACK)}")
    return FEEDBACK[kind]
