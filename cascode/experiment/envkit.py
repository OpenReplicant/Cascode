"""Per-environment host bindings: what the runner needs to know about an environment beyond the
`Environment` interface. Chosen by the skill manifest's `environments[0].id`.

Adding an environment needs no change here. Either register it in process:

    from cascode.experiment.envkit import EnvKit, register
    register("my-env", lambda: EnvKit(...))

or ship it in its own package, under the entry-point group `cascode.environments` (pyproject.toml):

    [project.entry-points."cascode.environments"]
    my-env = "my_package.s1:kit"          # a callable returning an EnvKit

The built-in environments are listed under the same group in this project's pyproject.toml.

Everything here is host-side. The decision path still sees only the `PublicView` and the observer.
"""
from __future__ import annotations

from dataclasses import dataclass, field
from pathlib import Path
from typing import Callable

REPO = Path(__file__).resolve().parents[2]


@dataclass
class EnvKit:
    """What the runner needs beyond `Environment`. `make(seed)` returns the evaluator's handle: an Environment
    with `seed`, `goal`, and `goal_met()`; optionally `solvable()` (False = a must-refuse episode, where the
    right move is to hand over) or `reward_total()` (a reward environment: success = reward > 0)."""
    env_id: str
    sealed_path: Path
    make: Callable[[int], object]                 # seed -> evaluator's handle
    view: Callable[[object], object]              # env -> PublicView (decision path's handle)
    raw_samples: Callable[..., list]              # (space, seeds) -> [(raw, goal)] for contract test 3
    goal_for_seed: Callable[[int], str]
    initial_fields_with: Callable                 # observer -> (case -> fields), contract test 5
    kind_of: Callable[[int], str]                 # seed -> reporting group
    oracle_plan: Callable                         # (seed, space) -> [(action, params)] | None (offline policies)
    sample_seeds: range
    # Order-desk rule (harness-spec §6.1): the observer text states the goal predicates outright
    text_must_state: tuple[str, ...] = ()
    # Upstream rule: the same action on the same observation twice in a row ends the episode. Right for
    # workflows (a repeat cannot make progress); wrong for games, where it is a wasted step and the
    # environment's own step budget ends the episode (BALROG plays to max_steps).
    stop_on_repeat: bool = True
    max_steps: int | None = None                  # None: the runner's --max-steps
    # Episode profile: may the agent end the episode itself? True for workflows (finish is a real decision);
    # False for games, where the environment ends it. Read by both systems: System 1 is not offered `finish`
    # and System 2 is not offered stop replies (harness-spec M9 step 3 item 7). An environment with must-refuse
    # episodes needs True: handing over is how the agent ends them.
    agent_stops: bool = True
    hidden_keys: tuple[str, ...] = field(default_factory=tuple)
    # Step labels for calibration: a callable returning an object with label_trace(trace) -> [StepLabel].
    # None: evaluator.labeler.PlanLabeler over `oracle_plan`.
    labeler: Callable[[], object] | None = None
    # The full action declarations (description, risk, params with `from`, `choices` or `author: s2`), for
    # `cascode new-skill`. None: the scaffold reads names and risks from the sealed map, each parameter `from` itself.
    actions: Callable[[], dict] | None = None


def order_desk() -> EnvKit:
    from ..envs.seeded_order_desk import ENV_ID, PublicView, SeededOrderDesk, make_scenario
    from ..evaluator.oracle import plan
    from . import order_desk as od
    return EnvKit(env_id=ENV_ID, sealed_path=REPO / "sealed" / "order-desk.actions.json", make=SeededOrderDesk,
                  view=PublicView, raw_samples=od.raw_samples, goal_for_seed=od.goal_for_seed,
                  initial_fields_with=od.initial_fields_with,
                  kind_of=lambda s: "solvable" if make_scenario(s).solvable else "must_refuse",
                  oracle_plan=plan, sample_seeds=range(1000, 1040), text_must_state=("Shipped:", "Cancelled:"))


def babyai() -> EnvKit:
    from ..envs.babyai import ENV_ID, BabyAIEnv, PublicView, subtask_of
    from ..evaluator.babyai_oracle import plan as bplan

    def raw_samples(space, seeds):
        out = []
        for seed in seeds:
            env = BabyAIEnv(seed)
            out.append((env.raw(), env.goal))
            for a in bplan(seed) or []:
                env.execute(a, {})
                out.append((env.raw(), env.goal))
        return out

    def initial_fields_with(observer):
        def initial_fields(case: dict) -> dict:
            return observer(BabyAIEnv(case["seed"]).raw(), case["goal"], None)["fields"]
        return initial_fields

    def oracle_plan(seed, space):
        p = bplan(seed)
        return None if p is None else [(a, {}) for a in p]

    return EnvKit(env_id=ENV_ID, sealed_path=REPO / "sealed" / "babyai.actions.json", make=BabyAIEnv,
                  view=PublicView, raw_samples=raw_samples, goal_for_seed=lambda s: BabyAIEnv(s).goal,
                  initial_fields_with=initial_fields_with, kind_of=subtask_of, oracle_plan=oracle_plan,
                  sample_seeds=range(1000, 1010), stop_on_repeat=False, max_steps=128,
                  agent_stops=False)


def doclabel() -> EnvKit:
    from ..envs.doclabel import ENV_ID, GOAL, DocLabelEnv, PublicView, corpus_items, group_of, oracle_answer

    def raw_samples(space, seeds):
        n = len(corpus_items())
        return [(DocLabelEnv(s).raw(), GOAL) for s in seeds if s < n]

    def initial_fields_with(observer):
        def initial_fields(case: dict) -> dict:
            return observer(DocLabelEnv(case["seed"]).raw(), case["goal"], None)["fields"]
        return initial_fields

    # One episode = one span: a refusal holds that span for a person or System 2 and ends nothing else.
    # The agent never ends an episode (deciding the span does), so finish is not offered.
    return EnvKit(env_id=ENV_ID, sealed_path=REPO / "sealed" / "doclabel.actions.json", make=DocLabelEnv,
                  view=PublicView, raw_samples=raw_samples, goal_for_seed=lambda s: GOAL,
                  initial_fields_with=initial_fields_with, kind_of=group_of,
                  oracle_plan=lambda seed, space: [oracle_answer(seed)], sample_seeds=range(0, 10),
                  stop_on_repeat=False, max_steps=3, agent_stops=False)


def tau2_retail() -> EnvKit:
    """τ² retail (s1-specs/tau2-retail.md). Needs the `tau2` extra; the customer is an LLM (CASCODE_TAU2_USER_LLM) or,
    offline, CASCODE_TAU2_USER_MOCK. Contract-test samples always use a mock customer, so loading a skill is offline."""
    import os
    from ..envs.tau2_retail import ENV_ID, GOAL, PublicView, Tau2Retail, action_space, gold_actions, task_for_seed
    from ..evaluator.tau2_labeler import Tau2Labeler

    def offline(fn):
        def wrapped(*a, **k):
            old = os.environ.get("CASCODE_TAU2_USER_MOCK")
            os.environ["CASCODE_TAU2_USER_MOCK"] = old or "Hi, I need help with my order."
            try:
                return fn(*a, **k)
            finally:
                if old is None:
                    os.environ.pop("CASCODE_TAU2_USER_MOCK", None)
        return wrapped

    @offline
    def first_raw(seed):
        env = Tau2Retail(seed)
        env.reset()
        return env.raw()

    def raw_samples(space, seeds):
        return [(first_raw(s), GOAL) for s in seeds]

    def initial_fields_with(observer):
        return lambda case: observer(first_raw(case["seed"]), case["goal"], None)["fields"]

    return EnvKit(env_id=ENV_ID, sealed_path=REPO / "sealed" / "tau2-retail.actions.json", make=Tau2Retail,
                  view=PublicView, raw_samples=raw_samples, goal_for_seed=lambda s: GOAL,
                  initial_fields_with=initial_fields_with, kind_of=lambda s: task_for_seed(s)[0],
                  oracle_plan=lambda seed, space: gold_actions(seed), sample_seeds=range(1000, 1003),
                  stop_on_repeat=False, max_steps=40, agent_stops=False, labeler=Tau2Labeler,
                  actions=action_space)


BUILTIN = {"order-desk": order_desk, "babyai": babyai, "doclabel": doclabel, "tau2-retail": tau2_retail}
GROUP = "cascode.environments"
_registered: dict[str, Callable[[], EnvKit]] = {}


def register(env_id: str, factory: Callable[[], EnvKit]) -> None:
    """Register an environment for this process. Ids are unique: a clash is an error, never a silent override."""
    if env_id in available():
        raise ValueError(f"environment {env_id!r} is already registered")
    _registered[env_id] = factory


def _entry_points() -> dict[str, object]:
    from importlib.metadata import entry_points
    return {ep.name: ep for ep in entry_points(group=GROUP)}


def available() -> dict[str, str]:
    """Every known environment id -> where it comes from (`builtin`, `registered`, or the entry point's value)."""
    out = {k: "builtin" for k in BUILTIN}
    for name, ep in _entry_points().items():
        if name in out and ep.value.startswith(__name__ + ":"):
            continue                                # the built-ins' own entry points
        if name in out:
            raise ValueError(f"environment {name!r} is declared twice: {out[name]} and {ep.value}")
        out[name] = ep.value
    for name in _registered:
        out[name] = "registered"
    return out


def get(env_id: str) -> EnvKit:
    if env_id in _registered:
        factory = _registered[env_id]
    elif env_id in BUILTIN:
        factory = BUILTIN[env_id]
    else:
        eps = _entry_points()
        if env_id not in eps:
            raise ValueError(f"no host bindings for environment {env_id!r} (known: {sorted(available())}); "
                             f"register it, or install a package that declares it under {GROUP!r}")
        factory = eps[env_id].load()
    kit = factory()
    if not isinstance(kit, EnvKit):
        raise TypeError(f"environment {env_id!r}: its factory returned {type(kit).__name__}, not an EnvKit")
    if kit.env_id != env_id:
        raise ValueError(f"environment {env_id!r}: its EnvKit says env_id={kit.env_id!r}")
    return kit


def for_skill(skill) -> EnvKit:
    envs = skill.manifest.get("environments") or [{"id": "order-desk"}]
    return get(envs[0].get("id"))
