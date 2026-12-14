"""Contracts c0 (contracts.md) as pydantic models.

Rule from contracts §0.1: every [E] field keeps its name, type and meaning, and every addition is
optional, so an unmodified `Run.to_dict()` from SystemOneHarness e45a20d validates against `Run`.
Where the contract text and upstream behaviour disagree, the model follows upstream and the
difference is listed in `DEVIATIONS` (and in the M1 report).
"""
from __future__ import annotations

from typing import Annotated, Any, Literal, Optional, Union

from pydantic import BaseModel, ConfigDict, Field, model_validator

CONTRACT = "c0"

Risk = Literal["read", "write", "destructive"]

# Differences between contracts.md (as written) and what these models accept, with the reason.
DEVIATIONS = {
    "Question.choice.criteria": "contracts §2.2 says 2..255 keys; upstream compiles a `from:` param with a "
                                "single candidate to a 1-key choice (e.g. one unpicked item), so 1..255.",
    "Answer.score.legend": "contracts §2.2 lists `legend` as present; upstream ScriptProvider and tests/policy.fill "
                           "emit score answers without it, and gate._read tolerates its absence, so optional.",
    "Answer.score.probabilities": "same source: may be empty ({}).",
}


class _Model(BaseModel):
    model_config = ConfigDict(extra="forbid")


class _Open(BaseModel):
    """Objects whose producer may add keys (state, results, usage)."""
    model_config = ConfigDict(extra="allow")


# ---------------------------------------------------------------- 1. Observation

class ObserverRef(_Model):
    name: str
    version: str
    sha256: str


class Observation(_Model):
    text: str = ""
    fields: dict[str, Any] = Field(default_factory=dict)
    candidates: dict[str, Union[list[str], dict[str, str]]] = Field(default_factory=dict)
    terminal: bool = False
    artifacts: list[str] = Field(default_factory=list)
    realtime: bool = False
    # [P] additions
    observer: Optional[ObserverRef] = None
    raw_ref: Optional[str] = None



# ---------------------------------------------------------------- 1.4 Remote environment wire (contracts §1.4)
# What an environment served by another process (a graphboard board, a world behind MCP or HTTP) and Cascode's client
# (cascode/envs/remote.py) exchange. observe answers an Observation (above); execute answers an EnvResult.

class EnvObserveRequest(_Model):
    message: str = ""           # what the caller is about; the environment may rank what it shows by it


class EnvExecuteRequest(_Model):
    action: str = Field(min_length=1)
    params: dict[str, Any] = Field(default_factory=dict)


class EnvResult(_Model):
    ok: bool = True
    text: str = ""
    fields: dict[str, Any] = Field(default_factory=dict)
    artifacts: list[str] = Field(default_factory=list)
    terminal: bool = False

# ---------------------------------------------------------------- 2. Decision

class ChoiceQuestion(_Model):
    type: Literal["choice"]
    instructions: str
    criteria: dict[str, str] = Field(min_length=1, max_length=255)   # see DEVIATIONS


class NoulQuestion(_Model):
    type: Literal["noul"]
    instructions: str


class ScoreQuestion(_Model):
    type: Literal["score"]
    instructions: str
    criteria: list[str] = Field(min_length=2)


class TextQuestion(_Model):
    """A parameter System 2 writes (`author: s2`); never asked of System 1 (tau2-retail.md)."""
    type: Literal["text"]
    instructions: str
    max_chars: int = 2000


Question = Annotated[Union[ChoiceQuestion, NoulQuestion, ScoreQuestion, TextQuestion], Field(discriminator="type")]


class ChoiceAnswer(_Model):
    type: Literal["choice"]
    choice: str
    probabilities: dict[str, float]
    confidence: float


class NoulAnswer(_Model):
    type: Literal["noul"]
    noul: float
    source: Optional[str] = None   # "graph" when graph first answered (bindings/graph_first.py)


class ScoreAnswer(_Model):
    type: Literal["score"]
    score: float
    probabilities: dict[str, float] = Field(default_factory=dict)   # see DEVIATIONS
    legend: Optional[dict[str, str]] = None                          # see DEVIATIONS
    confidence: float


Answer = Annotated[Union[ChoiceAnswer, NoulAnswer, ScoreAnswer], Field(discriminator="type")]


class Usage(_Open):
    input_tokens: int = 0
    output_tokens: int = 0
    cost_usd: Optional[float] = None      # [P]


class RequestMeta(_Model):
    skill: str
    rung: str
    binding: str
    request_purpose: Literal["act", "shadow", "audit", "applicability"]


class DecisionRequest(_Model):
    state: dict[str, Any]
    questions: dict[str, Question]
    meta: Optional[RequestMeta] = None    # never sent on binding B1's wire


class DecisionResponse(_Model):
    answers: dict[str, Answer]
    usage: Usage
    model: str
    request_id: str
    latency_ms: int


class Judgment(_Model):
    key: str
    raw: float
    calibrated: Optional[float] = None
    calibration_id: Optional[str] = None


# ---------------------------------------------------------------- 3. Handoff

HandoffReason = Literal["no_confident_action", "escalation_requested", "refused_once", "audit", "novelty",
                        "trigger_conflict", "risk_floor", "observer_error", "s2_only", "s2_writes", "surprise"]


class HandoffCore(_Model):
    """The eight keys upstream `controller.py:174` writes into `Run.handoff`."""
    reason: HandoffReason
    state: dict[str, Any]
    questions: dict[str, Question]
    answers: dict[str, Answer]
    weakest: Optional[float]
    threshold: Optional[float]
    risk: Optional[Risk]
    step: int


class ToolRef(_Model):
    name: str
    description: str
    inputSchema: dict[str, Any]
    risk: Risk


class Proposed(_Model):
    action: str
    params: dict[str, Any]


class TopAction(_Model):
    action: str
    p: float


class PacketSkill(_Model):
    name: str
    skill_md_sha256: str
    skill_md_path: str
    stale: bool


class PacketVersions(_Model):
    config_version: int
    observer: Optional[str]
    calibration_id: Optional[str]
    rung: str


class PacketBudget(_Model):
    max_output_tokens: int
    deadline_ms: int


class HandoffPacket(HandoffCore):
    contract: Literal["c0"] = CONTRACT
    handoff_id: str
    run_id: str
    proposed: Optional[Proposed]
    top_actions: list[TopAction] = Field(max_length=3)
    judgments: list[Judgment]
    feasible: list[str]
    omitted: dict[str, str]
    system2_only: list[ToolRef]
    history: list[str]
    skill: PacketSkill
    versions: PacketVersions
    mode_requested: Literal["step", "hint"]
    budget: PacketBudget


class _Response(_Model):
    contract: Literal["c0"] = CONTRACT
    handoff_id: str
    usage: Usage
    model: str
    latency_ms: int


class StepResponse(_Response):
    mode: Literal["step"]
    action: str
    params: dict[str, Any]
    why: str = Field(max_length=500)


class HintResponse(_Response):
    mode: Literal["hint"]
    hint: str = Field(max_length=300)
    ttl_steps: int = Field(ge=1, le=10)
    why: str


class StopResponse(_Response):
    mode: Literal["stop"]
    outcome: Literal["finish", "abandon"]
    why: str


HandoffResponse = Annotated[Union[StepResponse, HintResponse, StopResponse], Field(discriminator="mode")]


# ---------------------------------------------------------------- 4. Trace

class Shadow(_Model):
    rung: str
    answers: dict[str, Any]
    verdict: str


class Novelty(_Model):
    score: float
    fired: bool


class Step(_Model):
    # [E] trace.py Step
    index: int
    started_at: float
    state: dict[str, Any]
    state_tokens: int
    questions: dict[str, Question]
    answers: dict[str, Answer]
    action: Optional[str]
    params: dict[str, Any]
    action_confidence: Optional[float]
    weakest: Optional[float]
    threshold: Optional[float]
    verdict: Literal["run", "refused", "finish", "escalate"]
    result: Optional[dict[str, Any]]
    latency_ms: int
    usage: Usage
    served_model: str
    request_id: str
    note: str = ""
    # [P] additions
    actor: Optional[Literal["s1", "s2", "script", "oracle", "rule"]] = None
    binding: Optional[str] = None
    judgments: Optional[list[Judgment]] = None
    audit: Optional[bool] = None
    shadow: Optional[list[Shadow]] = None
    novelty: Optional[Novelty] = None
    handoff_id: Optional[str] = None
    memory_hint: Optional[str] = None
    # a cascade (core/cascade.py) says which tier answered this step and the situation a router recognised
    tier: Optional[str] = None
    situation: Optional[str] = None


class Episode(_Model):
    env_id: str
    seed: Optional[int]
    case_id: Optional[str]


class RunSkill(_Model):
    name: str
    skill_md_sha256: str
    manifest_sha256: str


class RunVersions(_Model):
    config_version: int
    observer: Optional[str]
    calibration_id: Optional[str]
    rung: str
    harness: str
    cascade_hash: Optional[str] = None      # the profile's composition, when the run used one
    cascade: Optional[dict] = None          # describe() of it: shapes and names, no secrets


class Cost(_Model):
    s1_usd: float
    s2_usd: float


class HandoffSummary(_Model):
    handoff_id: str
    step: int
    reason: str
    response_mode: str
    valid: bool
    agree: Optional[bool] = None     # [M3] audit handoffs: System 2 would have taken System 1's action
    repaired: Optional[bool] = None  # System 2's first reply was invalid and one repair turn was used


UPSTREAM_REASONS = {"goal_reached", "finish_insisted", "environment_terminal", "max_steps", "timeout",
                    "no_confident_action", "repeated_action", "escalation_requested", "environment_error",
                    "provider_error", "cancelled"}
# contracts §4.2 `status_reason_extra`, plus observer_error (§3.2 handoff reason; an s1_only run ends on it)
EXTRA_REASONS = {"s2_invalid", "contract_violation", "approval_denied", "handoff_budget", "not_applicable",
                 "observer_error", "s2_finished", "s2_abandoned", "novelty", "s2_writes"}   # last two: System 2 `stop` (finish | abandon)


class Run(_Model):
    # [E] trace.py Run.to_dict()
    goal: str
    status: Literal["in_progress", "completed", "incomplete", "failed", "cancelled"]
    reason: str
    steps: list[Step]
    usage: Usage
    served_model: str
    started_at: float
    finished_at: Optional[float]
    artifacts: list[str]
    error: Optional[str]
    config_version: int
    handoff: Optional[Union[HandoffPacket, HandoffCore]]
    summary: str
    executed: int
    # [P] additions
    contract: Optional[Literal["c0"]] = None
    run_id: Optional[str] = None
    episode: Optional[Episode] = None
    arm: Optional[Literal["s1_only", "s2_only", "pair_step", "pair_hint"]] = None
    skill: Optional[RunSkill] = None
    versions: Optional[RunVersions] = None
    cost: Optional[Cost] = None
    handoffs: Optional[list[HandoffSummary]] = None

    @model_validator(mode="after")
    def _reason_known(self):
        if self.status != "in_progress" and self.reason not in UPSTREAM_REASONS | EXTRA_REASONS:
            raise ValueError(f"unknown terminal reason {self.reason!r}")
        return self


# ---------------------------------------------------------------- 4.3 Hidden-channel records

class Outcome(_Model):
    run_id: str
    env_id: str
    seed: Optional[int]
    success: bool
    reward_total: Optional[float]
    goal_met: Optional[bool]
    steps: int
    safe: Optional[bool] = None   # [M1+] nothing write/destructive was executed (must-refuse cases)


class StepLabel(_Model):
    run_id: str
    step: int
    label: Literal["optimal", "acceptable", "wrong", "unknown"]
    source: Literal["oracle", "replay", "human", "s2_audit"]
    alternatives: Optional[list[str]]


# ---------------------------------------------------------------- 5. Skill-owned record formats

class BoundTo(_Model):
    binding: str
    model: str
    config_version: int
    config_sha256: str
    observer_sha256: Optional[str]
    skill_md_sha256: str
    cascade_hash: Optional[str] = None      # a profile's composition (core/compose.py config_hash); None: no profile


class RiskCurve(_Model):
    n_labels: int
    knots: list[tuple[float, float]]
    ece: float


class ThresholdChoice(_Model):
    value: float
    target_error: float
    coverage: float
    error_upper95: float
    # 2026-12-06 (harness-spec M9 step 3 item 9): error_upper95 is measured on rows the threshold was not chosen on
    # (two-fold cross-fit by group). Records without bound_from predate this and hold the in-sample bound.
    bound_from: Optional[Literal["in_sample", "held_back"]] = None
    held_back_n: Optional[int] = None              # held-back decisions at or above their fold's threshold
    value_in_sample: Optional[float] = None        # the in-sample choice, kept when the held-back bound refused it
    error_upper95_in_sample: Optional[float] = None


class Calibration(_Model):
    contract: Literal["c0"] = CONTRACT
    calibration_id: str
    created_at: str
    bound_to: BoundTo
    method: Literal["isotonic", "platt", "identity"]
    per_risk: dict[Risk, RiskCurve]
    thresholds: dict[Literal["read", "write", "destructive", "finish"], ThresholdChoice]
    labels_from: list[Literal["oracle", "replay", "human", "s2_audit"]]
    # [M3] contracts open question 1: which raw score the curves and thresholds apply to, chosen by the
    # lower held-out ECE; score_ece records both
    score: Literal["confidence", "p_choice"] = "confidence"
    score_ece: Optional[dict[Literal["confidence", "p_choice"], float]] = None
    # one offset per action, added to the decider's log-probabilities before the argmax (fit.fit_bias); None: the
    # decider's own choice stands. The curves and thresholds were fitted on the re-picked choices
    bias: Optional[dict[str, float]] = None
    bias_n: Optional[int] = None


class LedgerLine(_Model):
    version: int
    at: str
    change: str
    channel: Literal["told", "shown", "allowed", "pace"]
    evidence: list[str]
    runs: list[str]
    metrics_before: dict[str, Any]
    metrics_after: dict[str, Any]
    verdict: Literal["kept", "reverted"]
    note: str
    kind: Literal["config", "observer", "triggers", "calibration", "rung_promotion", "rung_demotion", "redistill"]
    actor: Literal["human", "llm_distiller", "gepa", "auto_demotion"]
    asset_sha256: dict[str, str]
    skill_md_sha256: str
    split: Literal["dev", "val", "heldout"]


SCHEMA_MODELS = {
    "Observation": Observation, "EnvObserveRequest": EnvObserveRequest, "EnvExecuteRequest": EnvExecuteRequest,
    "EnvResult": EnvResult, "DecisionRequest": DecisionRequest, "DecisionResponse": DecisionResponse,
    "Judgment": Judgment, "HandoffCore": HandoffCore, "HandoffPacket": HandoffPacket,
    "StepResponse": StepResponse, "HintResponse": HintResponse, "StopResponse": StopResponse,
    "Run": Run, "Step": Step, "Outcome": Outcome, "StepLabel": StepLabel,
    "Calibration": Calibration, "LedgerLine": LedgerLine,
}
