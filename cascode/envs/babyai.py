"""BabyAI as packaged by BALROG (harness-spec "Changes on 2026-12-03 (M9 decided ...)").

`BabyAIEnv(seed)` is one `BabyAI-MixedTrainLocal-v0` episode, configured as BALROG evaluates it:
`num_dists=0`, the five sub-tasks evaluated separately, BALROG's six actions (MiniGrid's `done`
unused), and the observation text `infos["descriptions"]` plus the mission.

Seeds: sub-task = `SUBTASKS[seed % 5]`, MiniGrid `reset(seed=seed)`. MiniGrid draws the sub-task in
the level's constructor from an unseeded generator, so (like BALROG's `make_babyai_env`) the level is
constructed until it has the sub-task, and then the seed fixes the episode (verified: identical
mission, grid and descriptions across constructions). One-room sub-tasks get 64 steps, two-room and
sequence ones 128 (MiniGrid computes `max_steps` from the room count and the instruction).

Hidden (evaluator-only, never in an observation): the reward, `goal_met()`, the full grid
(`grid_text()`, for `cascode watch`), and `snapshot()`/`restore()`. The decision path gets a
`PublicView`, which exposes reset/observe/execute/raw only.

Needs the `babyai` extra (MiniGrid fork, see pyproject.toml); importing this module without it raises
ImportError.
"""
from __future__ import annotations

import contextlib
import copy
import io

import gymnasium as gym
import minigrid
from ..core import Environment, Observation, Result

ENV_ID = "babyai"
TASK = "BabyAI-MixedTrainLocal-v0"
SUBTASKS = ("goto", "pickup", "open", "putnext", "pick_up_seq_go_to")
# BALROG evaluates 10 episodes per sub-task; the test split is 10 seeds of each
SPLITS = {"test": range(0, 50), "dev": range(1000, 1200), "val": range(2000, 2100), "heldout": range(5000, 5100)}
NUM_DISTS = 0           # BALROG config: envs.babyai_kwargs.num_dists

# harness action name -> (BALROG's name, MiniGrid action index)
ACTIONS = {"turn_left": ("turn left", 0), "turn_right": ("turn right", 1), "go_forward": ("go forward", 2),
           "pick_up": ("pick up", 3), "drop": ("drop", 4), "toggle": ("toggle", 5)}

minigrid.register_minigrid_envs()


def split_of(seed: int) -> str | None:
    return next((name for name, r in SPLITS.items() if seed in r), None)


def subtask_of(seed: int) -> str:
    return SUBTASKS[seed % len(SUBTASKS)]


def _quiet(fn, *a, **k):
    """MiniGrid prints level-generation retries ("Sampling rejected: ...") to stdout."""
    with contextlib.redirect_stdout(io.StringIO()):
        return fn(*a, **k)


def _make_level(subtask: str):
    for _ in range(1000):
        u = _quiet(gym.make, TASK, num_dists=NUM_DISTS).unwrapped
        if u.action_kinds[0].replace(" ", "_") == subtask:
            return u
    raise RuntimeError(f"no {TASK} level with sub-task {subtask!r} in 1000 constructions")


class BabyAIEnv(Environment):
    """`BabyAIEnv(seed)`: one seeded BabyAI episode. `goal` is the mission."""

    def __init__(self, seed: int):
        self.seed = int(seed)
        self.subtask = subtask_of(self.seed)
        self._u = _make_level(self.subtask)
        self.reset()

    # ------------------------------------------------------------ public surface
    def reset(self, goal: str | None = None) -> None:
        obs, info = _quiet(self._u.reset, seed=self.seed)
        self.goal = obs["mission"]
        self._descriptions = list(info["descriptions"])
        self._reward_total = 0.0
        self._terminated = self._truncated = False

    @property
    def terminal(self) -> bool:
        return self._terminated or self._truncated

    def raw(self) -> dict:
        """What BALROG shows the agent: the mission and the description lines (which say what is
        carried). Plus the step budget, which a player can count. No reward, no done flag."""
        return {"mission": self.goal, "descriptions": list(self._descriptions),
                "step": int(self._u.step_count), "max_steps": int(self._u.max_steps)}

    def observe(self) -> Observation:
        text = f"Mission: {self.goal}\n" + "\n".join(self._descriptions)
        return Observation(text=text, fields={"mission": self.goal, "descriptions": list(self._descriptions)},
                           candidates={}, terminal=self.terminal)

    def execute(self, action: str, params: dict) -> Result:
        if self.terminal:
            return Result(ok=False, text="The episode is over.", terminal=True)
        if action not in ACTIONS:
            return Result(ok=False, text=f"{action!r} is not an action.")
        _, reward, term, trunc, info = _quiet(self._u.step, ACTIONS[action][1])
        self._reward_total += float(reward)
        self._terminated, self._truncated = bool(term), bool(trunc)
        self._descriptions = list(info["descriptions"])
        return Result(ok=True, text="\n".join(self._descriptions),
                      fields={"step": int(self._u.step_count)}, terminal=self.terminal)

    def close(self) -> None:
        self._u.close()

    # ------------------------------------------------------------ hidden (evaluator only)
    def snapshot(self) -> dict:
        return {"seed": self.seed, "u": copy.deepcopy(self._u), "goal": self.goal,
                "descriptions": list(self._descriptions), "reward_total": self._reward_total,
                "terminated": self._terminated, "truncated": self._truncated}

    def restore(self, snap: dict) -> None:
        if snap.get("seed") != self.seed:
            raise ValueError("snapshot is from another seed")
        self._u = copy.deepcopy(snap["u"])
        self.goal, self._descriptions = snap["goal"], list(snap["descriptions"])
        self._reward_total, self._terminated, self._truncated = \
            snap["reward_total"], snap["terminated"], snap["truncated"]

    def goal_met(self) -> bool:
        """Success = reward > 0 (MiniGrid pays 1 - 0.9 * steps / max_steps on success, 0 on failure)."""
        return self._reward_total > 0

    def reward_total(self) -> float:
        return self._reward_total

    def state_key(self) -> tuple:
        """Everything that decides the future except the step count: agent pose, what is carried,
        the grid (objects, doors open or locked), and the instruction verifier's progress."""
        u = self._u
        c = u.carrying
        return (tuple(int(x) for x in u.agent_pos), int(u.agent_dir),
                None if c is None else (c.type, c.color), u.grid.encode().tobytes(), _verifier_state(u.instrs),
                self._terminated)

    def grid_text(self) -> str:
        """The full grid, one character pair per cell (for `cascode watch`; the agent sees only its
        7x7 view through the descriptions). Agent: >v<^ ; objects: type letter + colour letter."""
        u = self._u
        arrow = ">v<^"[u.agent_dir]
        rows = []
        for y in range(u.grid.height):
            row = []
            for x in range(u.grid.width):
                if (x, y) == tuple(u.agent_pos):
                    row.append(arrow + (_OBJ.get(u.carrying.type, "?") if u.carrying else " "))
                    continue
                cell = u.grid.get(x, y)
                if cell is None:
                    row.append(" .")
                elif cell.type == "wall":
                    row.append("##")
                elif cell.type == "door":
                    row.append(("L" if cell.is_locked else "/" if cell.is_open else "D") + cell.color[0])
                else:
                    row.append(_OBJ.get(cell.type, "?") + cell.color[0])
            rows.append("".join(row))
        return "\n".join(rows)


_OBJ = {"key": "K", "ball": "B", "box": "X", "goal": "G", "lava": "~"}


def _verifier_state(instr) -> tuple:
    out = []

    def walk(x):
        for name in ("a_done", "b_done"):
            if hasattr(x, name):
                out.append(str(getattr(x, name)))
        if hasattr(x, "preCarrying"):
            pc = x.preCarrying
            out.append(None if pc is None else (pc.type, pc.color))
        for name in ("instr_a", "instr_b"):
            if hasattr(x, name):
                walk(getattr(x, name))

    walk(instr)
    return tuple(out)


class PublicView(Environment):
    """What the decision path holds: observe/execute/reset/raw. No reward, goal check, snapshot or grid.

    In one Python process this prevents accidental access, not a determined one (the bound methods
    still lead back to the environment). The hard seal is process separation (harness-spec §7.1).
    """

    def __init__(self, env: BabyAIEnv):
        self._observe, self._execute, self._reset, self._raw = env.observe, env.execute, env.reset, env.raw
        self.goal = env.goal
        self.env_id = ENV_ID

    def reset(self, goal: str) -> None:
        self._reset(goal)

    def observe(self) -> Observation:
        return self._observe()

    def execute(self, action: str, params: dict) -> Result:
        return self._execute(action, params)

    def raw(self) -> dict:
        return copy.deepcopy(self._raw())


def hidden_literals(env: BabyAIEnv) -> list[str]:
    """Strings that would reveal hidden facts if they appeared in a decision state."""
    return ["goal_met", "reward", "reward_total", "subtask"]
