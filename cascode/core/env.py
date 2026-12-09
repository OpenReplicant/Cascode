"""Environment contract (modules.md §1): what a world or a port offers the loop.

`observe` and `execute` are the whole decision-path surface. A System 1 can only choose, so the
environment enumerates every value a parameter may take as candidates. What only the evaluator may
use (goal checks, reward, snapshots) is not part of this contract and never reaches the decision path.
"""
from __future__ import annotations

from abc import ABC, abstractmethod
from dataclasses import asdict, dataclass, field


@dataclass
class Observation:
    text: str = ""
    fields: dict = field(default_factory=dict)
    candidates: dict = field(default_factory=dict)   # name -> [values] or {value: description}
    terminal: bool = False
    artifacts: list[str] = field(default_factory=list)
    realtime: bool = False      # the world moves without waiting for a decision

    def to_dict(self) -> dict:
        return asdict(self)


@dataclass
class Result:
    ok: bool = True
    text: str = ""
    fields: dict = field(default_factory=dict)
    artifacts: list[str] = field(default_factory=list)
    terminal: bool = False

    def to_dict(self) -> dict:
        return asdict(self)


class Environment(ABC):
    def reset(self, goal: str | None = None) -> None:
        """Start a fresh episode. Optional."""

    @abstractmethod
    def observe(self) -> Observation: ...

    @abstractmethod
    def execute(self, action: str, params: dict) -> Result: ...

    def close(self) -> None:
        """Release what the environment holds. Optional."""
