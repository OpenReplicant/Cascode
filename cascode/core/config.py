"""A skill's reflex config (built from system1.yaml's policies and x-cascode): instructions, gate, encoder settings, tunables and the actions.

Unlike upstream's format, SKILL.md is never compiled into the instructions (skill-spec §5.2): the
reflex reads the short distilled instructions, System 2 reads SKILL.md.
"""
from __future__ import annotations

from dataclasses import dataclass, field
from pathlib import Path

import yaml

from .actions import DEFAULT_GATE, ActionSpace


@dataclass
class Config:
    version: int = 0
    instructions: str = ""
    gate: dict[str, float] = field(default_factory=lambda: dict(DEFAULT_GATE))
    encoder: dict = field(default_factory=dict)
    tunables: dict = field(default_factory=dict)
    objective: dict | None = None
    raw: dict = field(default_factory=dict)
    path: str | None = None

    @classmethod
    def from_dict(cls, d: dict, path: str | None = None) -> "Config":
        gate = {**DEFAULT_GATE, **{k: float(v) for k, v in (d.get("gate") or {}).items()}}
        return cls(int(d.get("version") or 0), str(d.get("instructions") or ""), gate, dict(d.get("encoder") or {}),
                   dict(d.get("tunables") or {}), dict(d["objective"]) if d.get("objective") else None, dict(d), path)

    @classmethod
    def load(cls, path: str | Path) -> "Config":
        p = Path(path)
        return cls.from_dict(yaml.safe_load(p.read_text()) or {}, path=str(p))

    def space(self) -> ActionSpace | None:
        if not self.raw.get("actions"):
            return None
        return ActionSpace.from_dict({**self.raw, "instructions": self.instructions, "gate": self.gate})
