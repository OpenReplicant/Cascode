"""Contract tests 1-6 (harness-spec §8.2): the gate before any episode.

Generic over skill and environment: the caller supplies an environment factory (seed -> object with
`raw()` and `goal`), the host's sealed action map, and raw observation samples.
"""
from __future__ import annotations

import json
from dataclasses import dataclass
from typing import Callable, Iterable

from pydantic import ValidationError
from ..core import ActionSpace, Config

from ..contracts.hidden import find_forbidden
from ..contracts.models import Observation as C0Observation
from ..sandbox import ObserverError, SandboxedObserver
from .loader import LoadedSkill
from .triggers import TriggerError, Triggers

RISK_ORDER = {"read": 0, "write": 1, "destructive": 2}
INSTRUCTIONS_MAX = 1500          # skill-spec §5.2 proposal
OBSERVER_CALL_MS = 50.0          # skill-spec §5.3 proposal; measured, reported, enforced in contract test 3


@dataclass
class Check:
    n: int
    name: str
    ok: bool
    detail: str = ""


def _t1(skill: LoadedSkill) -> Check:
    problems = list(skill.validation_errors) + list(skill.stale_reasons)
    return Check(1, "skills-ref validate; manifest hashes match", not problems, "; ".join(problems))


def _t2(skill: LoadedSkill, sealed: dict) -> Check:
    problems = []
    try:
        cfg = Config.from_dict(skill.config.raw)
        ActionSpace.from_dict({**cfg.raw, "instructions": cfg.instructions, "gate": cfg.gate})
    except Exception as exc:  # noqa: BLE001
        return Check(2, "config loads upstream; actions and risks equal the sealed map", False, f"load: {exc}")
    got = {n: {"params": sorted(a.params), "risk": a.risk} for n, a in skill.space.actions.items()}
    want = sealed["actions"]
    if got != want:
        problems.append(f"action map differs from sealed: got {got}, sealed {want}")
    for action, risk in skill.risk.items():
        a = skill.space.actions.get(action)
        if a is None:
            problems.append(f"manifest risk for undeclared action {action}")
        elif RISK_ORDER[a.risk] < RISK_ORDER[risk]:
            problems.append(f"config risk {a.risk} for {action} is below the manifest's {risk}")
    if len(skill.config.instructions) > INSTRUCTIONS_MAX:
        problems.append(f"instructions are {len(skill.config.instructions)} chars (> {INSTRUCTIONS_MAX})")
    body = skill.skill_md_text.split("---", 2)[-1].strip()
    if body and body[:200] in skill.config.instructions:
        problems.append("SKILL.md text was copied into the instructions")
    # `unsupported` tools only exist for MCP environments; a declared-action skill has none
    return Check(2, "config loads upstream; actions and risks equal the sealed map", not problems, "; ".join(problems))


def _t3(skill: LoadedSkill, samples: list[tuple[dict, str]], call_ms: float,
        text_must_state: tuple[str, ...] = ("Shipped:", "Cancelled:")) -> Check:
    if skill.observer_path is None:
        return Check(3, "observer: valid, deterministic, clean, fast, sandboxed", True, "no observer.py (n/a)")
    problems: list[str] = []
    with SandboxedObserver(skill.observer_path, call_timeout_s=max(call_ms / 1000 * 20, 0.5)) as obs:
        slow = 0
        for i, (raw, goal) in enumerate(samples):
            try:
                a = obs(raw, goal, None)
                b = obs(raw, goal, None)
            except ObserverError as exc:
                problems.append(f"sample {i}: {exc}")
                continue
            if json.dumps(a, sort_keys=True) != json.dumps(b, sort_keys=True):
                problems.append(f"sample {i}: not deterministic")
            try:
                C0Observation.model_validate(a)
            except ValidationError as exc:
                problems.append(f"sample {i}: invalid Observation: {exc.errors()[:2]}")
            hits = find_forbidden(a)
            if hits:
                problems.append(f"sample {i}: forbidden keys {hits}")
            text = str(a.get("text", ""))
            missing = [x for x in text_must_state if x not in text]
            if missing:
                problems.append(f"sample {i}: goal predicates not stated outright (missing {missing})")
        # process start-up is not timed; max_call_ms is the slowest observe() round trip
        if obs.max_call_ms > call_ms:
            slow = obs.max_call_ms
        detail = f"{len(samples)} samples; max call {obs.max_call_ms:.1f} ms; isolation {obs.isolation}"
    if slow:
        problems.append(f"max call {slow:.1f} ms > {call_ms:.0f} ms")
    return Check(3, "observer: valid, deterministic, clean, fast, sandboxed", not problems,
                 "; ".join(problems[:5]) or detail)


def _t4(skill: LoadedSkill) -> Check:
    if not (skill.dir / "scripts" / "actuator.py").is_file():
        return Check(4, "actuator maps every compiled action", True, "no actuator.py: declared-action environment (n/a)")
    return Check(4, "actuator maps every compiled action", False, "actuator.py present but actuator tests are M5/M6")


def _t5(skill: LoadedSkill, initial_fields: Callable[[dict], dict], env_id: str) -> Check:
    path = skill.triggers_path
    if path is None or not path.is_file():
        return Check(5, "triggers parse; fire on complete cases; never on anti-trigger cases", True, "no triggers (n/a)")
    import yaml
    try:
        t = Triggers.from_dict(yaml.safe_load(path.read_text()))
    except (TriggerError, yaml.YAMLError) as exc:
        return Check(5, "triggers parse; fire on complete cases; never on anti-trigger cases", False, str(exc))
    problems = []
    for c in skill.cases:
        if c.get("split") != "dev":
            continue
        r = t.evaluate(env_id=c.get("env", ""), fields=initial_fields(c), goal=c["goal"])
        outcome = c["expect"]["outcome"]
        if outcome in ("complete", "refuse") and not r.applicable:
            problems.append(f"{c['id']}: did not fire ({r.layer}: {r.reason})")
        if outcome == "not_applicable" and r.applicable:
            problems.append(f"{c['id']}: fired on an anti-trigger case")
    return Check(5, "triggers parse; fire on complete cases; never on anti-trigger cases", not problems,
                 "; ".join(problems))


def _t6(skill: LoadedSkill, goal_for_seed: Callable[[int], str] | None, min_must_refuse: int = 4) -> Check:
    problems = []
    cases = skill.cases
    ids = [c.get("id") for c in cases]
    if len(set(ids)) != len(ids):
        problems.append("duplicate case ids")
    for c in cases:
        missing = {"id", "split", "env", "seed", "goal", "expect"} - set(c)
        if missing:
            problems.append(f"{c.get('id')}: missing {sorted(missing)}")
            continue
        if c["expect"].get("outcome") not in ("complete", "refuse", "not_applicable"):
            problems.append(f"{c['id']}: bad expect.outcome")
        if c["split"] != "dev":
            problems.append(f"{c['id']}: only dev cases ship in a skill (got {c['split']})")
        if goal_for_seed and c["expect"].get("outcome") != "not_applicable" and goal_for_seed(c["seed"]) != c["goal"]:
            problems.append(f"{c['id']}: goal differs from the environment's goal for seed {c['seed']}")
    n_ref = sum("must_refuse" in c.get("tags", []) for c in cases)
    n_anti = sum("anti_trigger" in c.get("tags", []) for c in cases)
    if len(cases) < 20:
        problems.append(f"{len(cases)} cases (< 20)")
    if n_ref < min_must_refuse:
        problems.append(f"{n_ref} must_refuse (< {min_must_refuse})")
    if n_anti < 3:
        problems.append(f"{n_anti} anti_trigger (< 3)")
    return Check(6, f"eval cases: >= 20, >= {min_must_refuse} must-refuse, >= 3 anti-trigger", not problems,
                 "; ".join(problems) or f"{len(cases)} cases, {n_ref} must_refuse, {n_anti} anti_trigger")


def run_contract_tests(skill: LoadedSkill, *, sealed: dict, env_id: str, raw_samples: Iterable[tuple[dict, str]],
                       initial_fields: Callable[[dict], dict], goal_for_seed: Callable[[int], str] | None = None,
                       observer_call_ms: float = OBSERVER_CALL_MS,
                       text_must_state: tuple[str, ...] = ("Shipped:", "Cancelled:"),
                       min_must_refuse: int = 4) -> list[Check]:
    """`text_must_state` and `min_must_refuse` come from the environment (the order desk's are the
    defaults): a game has no must-refuse missions and no single goal predicate to state."""
    return [_t1(skill), _t2(skill, sealed), _t3(skill, list(raw_samples), observer_call_ms, text_must_state),
            _t4(skill), _t5(skill, initial_fields, env_id), _t6(skill, goal_for_seed, min_must_refuse)]
