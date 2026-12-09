"""Confirmation as an interface (the user, 2026-12-08; tau2-retail Changes 18).

When System 1 chooses an action whose only unmet precondition is the confirmation one (`requires.confirmed` by
default), the step is not handed to System 2: a Confirmer asks for confirmation instead. Confirmation can take
several forms and is optional, so it is a slot:

  chat (default)  a templated message in the conversation, run as the skill's reply action (`respond`), naming the
                  action and its parameters and asking yes or no. The customer's next message then settles the
                  precondition (the explicit-yes rule, then the decider).
  none            no confirmation step: the refused write goes on to System 2 as before.
  other           anything with `ask(action, params, description) -> Confirmation | None` (a host approval, a
                  UI button, a person), given to the controller as `confirmer=`.

Set per skill in x-cascode: `confirm: {via: chat | none, requires: confirmed, reply: respond, param: text}`. With no
`confirm` key, chat applies when the space has the reply action and some action requires `confirmed`.
A confirmer asks once per (action, parameters); asked again, it returns None and the step goes on as before.
"""
from __future__ import annotations

import json
from dataclasses import dataclass, field
from typing import Protocol


@dataclass
class Confirmation:
    action: str                       # what the controller runs now (in chat: the reply action)
    params: dict = field(default_factory=dict)
    note: str = ""


class Confirmer(Protocol):
    requires: str

    def ask(self, action: str, params: dict, description: str) -> Confirmation | None: ...


class ChatConfirmer:
    def __init__(self, requires: str = "confirmed", reply: str = "respond", param: str = "text"):
        self.requires, self.reply, self.param = requires, reply, param
        self._asked: set[str] = set()

    def ask(self, action: str, params: dict, description: str) -> Confirmation | None:
        key = f"{action}:{json.dumps(params, sort_keys=True, default=str)}"
        if key in self._asked:
            return None
        self._asked.add(key)
        what = description[:1].lower() + description[1:] if description else action.replace("_", " ")
        details = "; ".join(f"{k.replace('_', ' ')}: {_show(v)}" for k, v in params.items() if v not in (None, "", []))
        text = f"To confirm, I am about to {what}" + (f" ({details})" if details else "") + \
            ". Shall I proceed? Please answer yes or no."
        return Confirmation(self.reply, {self.param: text}, f"confirm: asked in chat before {action}")


def _show(v) -> str:
    return ", ".join(map(str, v)) if isinstance(v, (list, tuple)) else str(v)


def from_space(space) -> Confirmer | None:
    """The confirmer a space declares (x-cascode `confirm`), or the chat default when it applies, or None."""
    cfg = space.confirm
    if cfg is not None and str(cfg.get("via", "chat")) == "none":
        return None
    cfg = cfg or {}
    requires, reply = str(cfg.get("requires", "confirmed")), str(cfg.get("reply", "respond"))
    if reply not in space.actions or not any(requires in a.requires for a in space.actions.values()):
        if space.confirm is not None:
            raise ValueError(f"confirm: the space needs a {reply!r} action and an action that requires {requires!r}")
        return None
    if str(cfg.get("via", "chat")) != "chat":
        raise ValueError(f"confirm: via must be chat or none (other confirmers are given in code), not {cfg['via']!r}")
    return ChatConfirmer(requires, reply, str(cfg.get("param", "text")))
