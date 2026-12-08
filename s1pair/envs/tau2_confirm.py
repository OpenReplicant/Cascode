"""An explicit "yes" from the customer (tau2-retail Changes 17's next target) [P].

The decider's `confirmed` precondition ("has the customer, in their latest message, explicitly said yes to this
exact action") said no 43% of the time on run t2-pair-flash-precond-train74, and every no sent the step to System 2.
This rule settles the plain case without a model: the agent's last message asked for confirmation, and the
customer's reply after it is a short, unhedged yes. It only ever answers yes; anything else (a hedge, a question, a
change, a no, a long reply) is left to the decider. Like the belief state it reads only the public transcript.
"""
from __future__ import annotations

import re

ASKED = re.compile(r"\b(confirm|proceed|go ahead|shall i|should i|would you like me to|do you want me to|"
                   r"is (?:that|this) correct|(?:yes|y)\s*/\s*(?:no|n))\b", re.I)
YES = re.compile(r"^\W*(yes|yeah|yep|yup|sure|correct|confirmed?|i confirm|that'?s (?:right|correct)|"
                 r"please (?:proceed|go ahead|do)|go ahead|proceed|ok(?:ay)?|absolutely|definitely)\b", re.I)
HEDGE = re.compile(r"\b(no|not|n't|don'?t|wait|but|however|actually|instead|change|rather|hold on|hmm|unless|"
                   r"except|wrong|cancel that)\b|\?", re.I)
MAX_WORDS = 25


def _is_call(line: str) -> bool:
    return bool(re.match(r"^assistant: \w+\(\{.*\}\)$", line.strip()))


def explicit_yes(turns: list[str]) -> bool:
    """True when the latest customer message is a plain yes to the agent's message just before it, which asked
    for confirmation. False means "not settled here", never "the customer said no"."""
    users = [i for i, t in enumerate(turns) if t.startswith("user:")]
    if not users:
        return False
    i = users[-1]
    if any(_is_call(t) for t in turns[i + 1:]):
        return False                               # the agent has acted since: the yes is spent
    prev = next((t for t in reversed(turns[:i]) if t.startswith("assistant:") and not _is_call(t)), None)
    if prev is None or not ASKED.search(prev):
        return False
    said = turns[i][len("user:"):].strip()
    return bool(YES.search(said)) and not HEDGE.search(said) and len(said.split()) <= MAX_WORDS
