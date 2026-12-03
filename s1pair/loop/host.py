"""Host policy (harness-spec §3.3): one YAML owned by the host, sealed from the optimizer.

    risk_floor: {ship: destructive}     effective risk = max(skill or tool risk, floor)
    require_approval: [cancel_order]    any actor; decided outside every model
    approval_source: auto_deny          auto_deny | auto_allow | human (human needs an approver callback)
    thresholds: {read: 0.5, write: 0.8, destructive: 0.95, finish: 0.5}
    budgets: {max_steps: 40, max_handoffs: 10, s2_max_output_tokens: 600}
    realtime_read_override: false       upstream runs refused read actions in real time; off by default
    audit: {rate: 0.05, seed: 0}        [M3] sample passing System 1 steps for a System 2 audit (§4)

`approval_source` is named here; §3.3 gives the values in a comment but no key.
Audits need a System 2; in `s1_only` (none) they are skipped. Sampling is a pure function of
(seed, run_id, step), so a rerun samples the same steps whatever the worker count.
"""
from __future__ import annotations

import copy
import random
from dataclasses import dataclass, field
from pathlib import Path
from typing import Callable

import yaml
from systemone_harness import ActionSpace

RISK_ORDER = {"read": 0, "write": 1, "destructive": 2}
KEYS = {"risk_floor", "require_approval", "approval_source", "thresholds", "budgets", "realtime_read_override",
        "system2_only_allowed", "audit"}


class HostPolicyError(ValueError):
    pass


@dataclass
class HostPolicy:
    risk_floor: dict[str, str] = field(default_factory=dict)
    require_approval: list[str] = field(default_factory=list)
    approval_source: str = "auto_deny"
    thresholds: dict[str, float] | None = None
    max_steps: int = 40
    max_handoffs: int = 10
    s2_max_output_tokens: int = 600
    realtime_read_override: bool = False
    approver: Callable[[str, dict, str], bool] | None = None     # (action, params, actor) -> approved
    audit_rate: float = 0.0
    audit_seed: int = 0

    @classmethod
    def from_dict(cls, d: dict | None) -> "HostPolicy":
        d = dict(d or {})
        unknown = set(d) - KEYS
        if unknown:
            raise HostPolicyError(f"unknown host policy keys {sorted(unknown)}")
        for a, r in (d.get("risk_floor") or {}).items():
            if r not in RISK_ORDER:
                raise HostPolicyError(f"risk_floor.{a}: {r!r} is not a risk")
        src = d.get("approval_source", "auto_deny")
        if src not in ("auto_deny", "auto_allow", "human"):
            raise HostPolicyError(f"approval_source {src!r}")
        if d.get("system2_only_allowed"):
            raise HostPolicyError("system2_only_allowed needs MCP tools; not built")
        b = d.get("budgets") or {}
        audit = dict(d.get("audit") or {})
        if set(audit) - {"rate", "seed"}:
            raise HostPolicyError(f"audit: unknown keys {sorted(set(audit) - {'rate', 'seed'})}")
        rate = float(audit.get("rate", 0.0))
        if not 0.0 <= rate <= 1.0:
            raise HostPolicyError(f"audit.rate {rate} is not in [0, 1]")
        return cls(risk_floor=dict(d.get("risk_floor") or {}), require_approval=list(d.get("require_approval") or []),
                   approval_source=src, thresholds=dict(d["thresholds"]) if d.get("thresholds") else None,
                   max_steps=int(b.get("max_steps", 40)), max_handoffs=int(b.get("max_handoffs", 10)),
                   s2_max_output_tokens=int(b.get("s2_max_output_tokens", 600)),
                   realtime_read_override=bool(d.get("realtime_read_override", False)),
                   audit_rate=rate, audit_seed=int(audit.get("seed", 0)))

    @classmethod
    def load(cls, path: str | Path) -> "HostPolicy":
        return cls.from_dict(yaml.safe_load(Path(path).read_text()))

    def apply(self, space: ActionSpace) -> ActionSpace:
        """A copy of `space` with risks raised to the floor (never lowered) and the host's thresholds."""
        out = copy.deepcopy(space)
        for name, floor in self.risk_floor.items():
            a = out.actions.get(name)
            if a is not None and RISK_ORDER[floor] > RISK_ORDER[a.risk]:
                a.risk = floor
        if self.thresholds:
            for k, v in self.thresholds.items():
                if k not in out.gate:
                    raise HostPolicyError(f"thresholds: unknown level {k!r}")
                out.gate[k] = float(v)
        return out

    def audit_sampled(self, run_id: str, step: int) -> bool:
        if self.audit_rate <= 0.0:
            return False
        return random.Random(f"audit/{self.audit_seed}/{run_id}/{step}").random() < self.audit_rate

    def approve(self, action: str, params: dict, actor: str) -> bool:
        if action not in self.require_approval:
            return True
        if self.approval_source == "auto_allow":
            return True
        if self.approval_source == "human":
            if self.approver is None:
                raise HostPolicyError("approval_source human needs an approver callback")
            return bool(self.approver(action, params, actor))
        return False
