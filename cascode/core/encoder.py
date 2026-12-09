"""Encoder (modules.md §7): the state a decider reads, within a token budget.

State: {goal, instructions?, observation: {summary, **fields}, history?, memory?}. Over budget, it
gives up, in order: the oldest history lines (one at a time, keeping the newest), the summary beyond
2000 characters, memory, the history, then observation fields largest first. Each loss is recorded.
"""
from __future__ import annotations

from dataclasses import dataclass, field

from .util import estimate_tokens

SUMMARY_MAX = 2000


@dataclass
class Encoded:
    state: dict
    tokens: int
    truncations: list[str] = field(default_factory=list)


class StateEncoder:
    def __init__(self, budget_tokens: int = 24000, history_steps: int = 8, instructions: str = "",
                 keep: str = "head", summary_max: int = SUMMARY_MAX):
        """`keep`: which end of a long observation text survives a clip: `head` (default) or `tail` (a
        transcript, whose latest turns matter most)."""
        self.budget, self.history_steps, self.instructions = budget_tokens, history_steps, instructions
        self.keep, self.summary_max = keep, summary_max

    def encode(self, goal: str, observation, steps: list, memory: dict | None = None,
               task_instructions: str = "") -> Encoded:
        state: dict = {"goal": goal}
        guidance = " ".join(x for x in (self.instructions, task_instructions) if x)
        if guidance:
            state["instructions"] = guidance
        state["observation"] = {"summary": observation.text, **(observation.fields or {})}
        history = [s.line() for s in steps][-self.history_steps:]
        if history:
            state["history"] = history
        if memory:
            state["memory"] = memory
        cuts: list[str] = []
        tokens = estimate_tokens(state)
        for cut in _cuts(state, self.keep, self.summary_max):
            if tokens <= self.budget:
                break
            note = cut()
            if note:
                cuts.append(note)
                tokens = estimate_tokens(state)
        return Encoded(state, tokens, cuts)


def _cuts(state: dict, keep: str = "head", summary_max: int = SUMMARY_MAX):
    obs = state["observation"]

    def oldest_line():
        state["history"] = state["history"][1:]
        return "dropped the oldest history line"

    for _ in range(max(len(state.get("history") or []) - 1, 0)):
        yield oldest_line

    def clip():
        if len(obs.get("summary", "")) <= summary_max:
            return None
        s = obs["summary"]
        obs["summary"] = ("… " + s[-summary_max:]) if keep == "tail" else (s[:summary_max] + " …")
        return (f"clipped the observation summary to its last {summary_max} characters" if keep == "tail"
                else f"clipped the observation summary to {summary_max} characters")

    def drop(key, note):
        def f():
            if key not in state:
                return None
            del state[key]
            return note
        return f

    def biggest_field():
        names = [k for k in obs if k != "summary"]
        if not names:
            return None
        big = max(names, key=lambda k: estimate_tokens(obs[k]))
        del obs[big]
        return f"dropped observation field {big!r}"

    yield clip
    yield drop("memory", "dropped memory")
    yield drop("history", "dropped history")
    for _ in range(len([k for k in obs if k != "summary"])):
        yield biggest_field
