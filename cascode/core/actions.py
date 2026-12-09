"""Action space and compiler (modules.md §4).

A declaration of everything a System 1 may choose (actions with a risk level, each parameter a finite
set), compiled once per step into a `questions` map: `next_action`, `goal_reached`, guards, and one
question per parameter keyed `<action>__<param>`. Free-text parameters are rejected at load time, except
those System 2 writes (`author: s2`, e.g. a reply to a customer): System 1 is never asked them; choosing their
action routes the step to System 2 (handoff reason `s2_writes`; tau2-retail.md).
"""
from __future__ import annotations

from dataclasses import dataclass, field

RISKS = ("read", "write", "destructive")
FINISH, ESCALATE, NEXT_ACTION, GOAL_REACHED = "finish", "escalate", "next_action", "goal_reached"
RESERVED = (FINISH, ESCALATE, NEXT_ACTION, GOAL_REACHED)
MAX_OPTIONS = 255
DEFAULT_GATE = {"read": 0.5, "write": 0.7, "destructive": 0.9, "finish": 0.5}
FINISH_DESCRIPTION = "The goal is fully achieved as far as the observation shows; stop here."
ESCALATE_DESCRIPTION = "No available action fits the situation; ask for help and stop."
NEXT_ACTION_INSTRUCTIONS_NO_FINISH = "Given the goal, the observation and the history, choose the single best next action."
NEXT_ACTION_INSTRUCTIONS = NEXT_ACTION_INSTRUCTIONS_NO_FINISH + " Choose `finish` only when the goal is already achieved."
GOAL_REACHED_INSTRUCTIONS = "Is the goal already fully achieved according to the observation?"


class ActionSpaceError(ValueError):
    """A declaration a System 1 could not act on. Raised at load time."""


@dataclass
class Param:
    name: str
    instructions: str = ""
    choices: dict[str, str] | None = None     # fixed set: value -> description
    from_field: str | None = None             # an environment candidate list
    flag: bool = False                        # yes / no
    levels: list[str] | None = None           # an ordered scale
    optional: bool = False
    default: object = None
    author: str | None = None                 # "s2": free text that only System 2 writes
    max_chars: int = 2000

    @property
    def kind(self) -> str:
        if self.author == "s2":
            return "s2_text"
        if self.choices is not None:
            return "choices"
        if self.from_field:
            return "candidates"
        if self.flag:
            return "flag"
        return "levels" if self.levels else "free"

    @classmethod
    def parse(cls, name: str, d: dict | None) -> "Param":
        d = d or {}
        ch = d.get("choices")
        if isinstance(ch, list):
            ch = {str(c): str(c) for c in ch}
        p = cls(name, str(d.get("instructions") or ""),
                {str(k): str(v) for k, v in ch.items()} if isinstance(ch, dict) else None,
                d.get("from"), bool(d.get("flag", False)),
                [str(x) for x in d["levels"]] if d.get("levels") else None,
                bool(d.get("optional", False)), d.get("default"), d.get("author"), int(d.get("max_chars") or 2000))
        if p.author not in (None, "s2"):
            raise ActionSpaceError(f"parameter {name!r}: author must be s2 or absent, not {p.author!r}")
        if p.kind == "free":
            raise ActionSpaceError(f"parameter {name!r} would need free text: declare `choices`, `from`, `flag` "
                                   "or `levels`. A System 1 chooses; it does not write.")
        if p.choices is not None and len(p.choices) > MAX_OPTIONS:
            raise ActionSpaceError(f"parameter {name!r} declares {len(p.choices)} choices (at most {MAX_OPTIONS})")
        if p.levels is not None and len(p.levels) < 2:
            raise ActionSpaceError(f"parameter {name!r} needs at least two levels")
        return p

    def to_dict(self) -> dict:
        d: dict = {"instructions": self.instructions}
        if self.choices is not None:
            d["choices"] = dict(self.choices)
        if self.from_field:
            d["from"] = self.from_field
        if self.flag:
            d["flag"] = True
        if self.levels:
            d["levels"] = list(self.levels)
        if self.optional:
            d["optional"], d["default"] = True, self.default
        if self.author:
            d["author"], d["max_chars"] = self.author, self.max_chars
        return d

    def question(self, candidates: dict, key: str, truncated: dict) -> dict | None:
        """This parameter's question for one step, or None when the environment offers no candidates."""
        text = self.instructions or f"What value of {self.name}?"
        if self.kind == "s2_text":
            return {"type": "text", "instructions": text, "max_chars": self.max_chars}
        if self.kind == "choices":
            return {"type": "choice", "instructions": text, "criteria": dict(self.choices)}
        if self.kind == "flag":
            return {"type": "noul", "instructions": text}
        if self.kind == "levels":
            return {"type": "score", "instructions": text, "criteria": list(self.levels)}
        raw = candidates.get(self.from_field)
        if not raw:
            return None
        opts = {str(k): str(v) for k, v in (raw.items() if isinstance(raw, dict) else ((v, v) for v in raw))}
        if len(opts) > MAX_OPTIONS:
            truncated[key] = len(opts) - MAX_OPTIONS
            opts = dict(list(opts.items())[:MAX_OPTIONS])
        return {"type": "choice", "instructions": text, "criteria": opts}


@dataclass
class Action:
    name: str
    description: str
    risk: str = "write"
    params: dict[str, Param] = field(default_factory=dict)
    # Preconditions (plan §2d, customer-word beliefs): yes/no questions about the situation, asked only when this
    # action is chosen (key `<action>__requires__<name>`). The action runs only if each is a confident yes: the
    # probability of yes is the judgment the gate compares, so a likely "no" refuses the step.
    requires: dict[str, str] = field(default_factory=dict)

    @property
    def s2_writes(self) -> bool:
        """System 2 writes part of this action, so System 1 may choose it but never run it."""
        return any(p.kind == "s2_text" for p in self.params.values())

    @classmethod
    def parse(cls, name: str, d: dict) -> "Action":
        if name in RESERVED:
            raise ActionSpaceError(f"{name!r} is a reserved action name")
        risk = str(d.get("risk") or "write")
        if risk not in RISKS:
            raise ActionSpaceError(f"action {name!r}: risk must be one of {RISKS}, not {risk!r}")
        if not d.get("description"):
            raise ActionSpaceError(f"action {name!r} has no description; it is what the model reads to choose it")
        req = d.get("requires") or {}
        if not isinstance(req, dict) or not all(isinstance(v, str) and v for v in req.values()):
            raise ActionSpaceError(f"action {name!r}: requires maps a name to a yes/no question")
        return cls(name, str(d["description"]), risk,
                   {pn: Param.parse(pn, pd) for pn, pd in (d.get("params") or {}).items()},
                   {str(k): v for k, v in req.items()})


@dataclass
class Guard:
    """A question asked every step beside the action, for the host's own use."""
    name: str
    instructions: str
    type: str = "noul"
    criteria: object = None

    def question(self) -> dict:
        q: dict = {"type": self.type, "instructions": self.instructions}
        if self.criteria is not None:
            q["criteria"] = self.criteria
        return q


@dataclass
class Compiled:
    questions: dict
    param_keys: dict[str, dict[str, str]]     # action -> param -> question key
    stated_keys: dict[str, dict[str, str]]    # action -> optional param -> "was it stated?" question key
    feasible: list[str]
    omitted: dict[str, str]                   # action -> why it is not offered this step
    truncated: dict[str, int]                 # question key -> options dropped

    @property
    def s1_questions(self) -> dict:
        """What System 1 is asked: everything but the text System 2 writes."""
        return {k: q for k, q in self.questions.items() if q.get("type") != "text"}


@dataclass
class ActionSpace:
    actions: dict[str, Action]
    gate: dict[str, float] = field(default_factory=lambda: dict(DEFAULT_GATE))
    guards: list[Guard] = field(default_factory=list)
    escalate: bool = True
    instructions: str = ""
    two_request: bool = False
    # Whether the agent may end the episode (the environment profile's `agent_stops`). False for games, where
    # the environment ends it (BALROG offers no "finish"): no `finish` choice and no `goal_reached` question.
    # Last, keyword-only in practice: `from_dict` passes the fields above by position.
    finish: bool = True
    confirm: dict | None = None       # x-cascode `confirm` (core/confirm.py); None: the default applies

    @classmethod
    def from_dict(cls, d: dict) -> "ActionSpace":
        raw = d.get("actions") or {}
        if not raw:
            raise ActionSpaceError("an action space needs at least one action")
        gate = dict(DEFAULT_GATE)
        for k, v in (d.get("gate") or {}).items():
            if k not in gate:
                raise ActionSpaceError(f"gate: unknown level {k!r}; levels are {tuple(gate)}")
            gate[k] = float(v)
        guards = [Guard(n, str(g.get("instructions") or ""), str(g.get("type") or "noul"), g.get("criteria"))
                  for n, g in (d.get("guards") or {}).items()]
        for g in guards:
            if g.name in (NEXT_ACTION, GOAL_REACHED) or "__" in g.name:
                raise ActionSpaceError(f"guard {g.name!r}: reserved or malformed name")
        confirm = d.get("confirm")
        if confirm is not None and not isinstance(confirm, dict):
            raise ActionSpaceError("confirm: a mapping, e.g. {via: chat} or {via: none}")
        return cls({n: Action.parse(n, a or {}) for n, a in raw.items()}, gate, guards,
                   bool(d.get("escalate", True)), str(d.get("instructions") or ""), bool(d.get("two_request", False)),
                   confirm=dict(confirm) if confirm is not None else None)

    def compile(self, candidates: dict | None = None, disabled: set[str] | None = None) -> Compiled:
        candidates, disabled = candidates or {}, disabled or set()
        param_qs: dict = {}
        param_keys: dict = {}
        stated_keys: dict = {}
        omitted: dict = {}
        truncated: dict = {}
        feasible: list[str] = []
        for name, action in self.actions.items():
            if name in disabled:
                omitted[name] = "disabled"
                continue
            qs, keys, stated, missing = {}, {}, {}, None
            for pname, p in action.params.items():
                key = f"{name}__{pname}"
                q = p.question(candidates, key, truncated)
                if q is None:
                    missing = pname
                    break
                qs[key], keys[pname] = q, key
                if p.optional and p.kind != "s2_text":
                    stated[pname] = skey = f"{key}__stated"
                    qs[skey] = {"type": "noul", "instructions": (
                        f"Does the goal or the observation say anything about {pname} for the action {name!r}? "
                        "Answer no when it is left unspecified.")}
            for rname, text in action.requires.items():
                qs[f"{name}__requires__{rname}"] = {"type": "noul", "instructions": text}
            if missing is not None:
                omitted[name] = f"no candidates for {missing!r} this step"
                continue
            feasible.append(name)
            param_qs.update(qs)
            param_keys[name], stated_keys[name] = keys, stated
        criteria = {n: self.actions[n].description for n in feasible}
        if self.finish:
            criteria[FINISH] = FINISH_DESCRIPTION
        if self.escalate:
            criteria[ESCALATE] = ESCALATE_DESCRIPTION
        questions = {NEXT_ACTION: {"type": "choice",
                                  "instructions": NEXT_ACTION_INSTRUCTIONS if self.finish
                                  else NEXT_ACTION_INSTRUCTIONS_NO_FINISH, "criteria": criteria},
                     **({GOAL_REACHED: {"type": "noul", "instructions": GOAL_REACHED_INSTRUCTIONS}}
                        if self.finish else {}),
                     **{g.name: g.question() for g in self.guards}, **param_qs}
        return Compiled(questions, param_keys, stated_keys, feasible, omitted, truncated)

    def to_dict(self) -> dict:
        return {"actions": {n: {"description": a.description, "risk": a.risk,
                                "params": {pn: p.to_dict() for pn, p in a.params.items()},
                                **({"requires": dict(a.requires)} if a.requires else {})}
                            for n, a in self.actions.items()},
                "gate": dict(self.gate),
                "guards": {g.name: {"type": g.type, "instructions": g.instructions, "criteria": g.criteria}
                           for g in self.guards},
                "escalate": self.escalate, "instructions": self.instructions, "two_request": self.two_request}
