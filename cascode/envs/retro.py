"""A generic emulator environment over stable-retro (plan §6a, 2026-12-09): any game it supports, pixels and buttons only.

`RetroEnv(game, state)` shows the agent the screen as a PNG file (an observation artifact) and the game's button names,
and nothing else. There is no game-specific code: what the screen means is for the agent to find out, and System 2
adds the observers (what is on the screen) and the actuators (button sequences as named actions) the harness lacks.

Actions (the primitives; macros are what System 2 writes on top):
    press {"buttons": ["RIGHT", "A"], "frames": 4}   hold those buttons for that many emulator frames
    wait  {"frames": 4}                              hold nothing

Hidden (evaluator-only, never in an observation): the integration's reward, `info` (the game's RAM variables, so
RAM is allowed only to check a vision-built observer against ground truth), and snapshot()/restore() of the emulator
state. The decision path gets a `PublicView`.

The game's ROM is the user's own, imported with `python -m stable_retro.import DIR`; it is never committed or copied
into a run. Needs the `retro` extra; importing this module without it raises ImportError.
"""
from __future__ import annotations

import copy
import struct
import tempfile
import zlib
from pathlib import Path

import numpy as np
import stable_retro as retro

from ..core import Environment, Observation, Result

ENV_ID = "retro"
MAX_FRAMES_PER_ACTION = 60


def png_bytes(rgb: np.ndarray) -> bytes:
    """An RGB uint8 array (H, W, 3) as PNG bytes, without an imaging library."""
    h, w, _ = rgb.shape
    raw = b"".join(b"\x00" + rgb[y].tobytes() for y in range(h))

    def chunk(tag: bytes, data: bytes) -> bytes:
        body = tag + data
        return struct.pack(">I", len(data)) + body + struct.pack(">I", zlib.crc32(body) & 0xFFFFFFFF)

    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(raw, 6)) + chunk(b"IEND", b""))


class RetroEnv(Environment):
    """`RetroEnv(game, state, out_dir, max_steps)`: one episode of an emulated game. `goal` is stated generically."""

    def __init__(self, game: str, state: str | None = None, out_dir: str | Path | None = None, max_steps: int = 600):
        self.game, self.max_steps = game, int(max_steps)
        kw = {} if state is None else {"state": state}
        self._env = retro.make(game, render_mode=None, **kw)
        self.buttons = [b for b in self._env.buttons if b]   # the real buttons; the console has unused slots
        self._index = {b: i for i, b in enumerate(self._env.buttons) if b}
        self.out_dir = Path(out_dir) if out_dir else Path(tempfile.mkdtemp(prefix="cascode-retro-"))
        self.out_dir.mkdir(parents=True, exist_ok=True)
        self.reset()

    # ------------------------------------------------------------ public surface
    def reset(self, goal: str | None = None) -> None:
        self._frame, self._info = self._env.reset()
        self.goal = goal or "Play the game; do as well as you can."
        self.step = 0
        self.frames = 0
        self._reward_total = 0.0
        self._terminated = self._truncated = False
        self._shot = self._save_frame()

    @property
    def terminal(self) -> bool:
        return self._terminated or self._truncated or self.step >= self.max_steps

    def _save_frame(self) -> str:
        path = self.out_dir / f"{self.game}-{self.frames:07d}.png"
        path.write_bytes(png_bytes(self._frame))
        return str(path)

    def raw(self) -> dict:
        """What the agent may see: the screen (a file), its size, the button names, the step and frame counts."""
        h, w, _ = self._frame.shape
        return {"frame": self._shot, "size": [w, h], "buttons": list(self.buttons),
                "step": self.step, "frames": self.frames, "max_steps": self.max_steps}

    def observe(self) -> Observation:
        h, w, _ = self._frame.shape
        text = f"Screen {w}x{h}, saved as {self._shot}. Buttons: {', '.join(self.buttons)}."
        return Observation(text=text, fields={"frame": self._shot, "buttons": list(self.buttons)},
                           candidates={"buttons": list(self.buttons)}, terminal=self.terminal,
                           artifacts=[self._shot], realtime=True)

    def execute(self, action: str, params: dict) -> Result:
        if self.terminal:
            return Result(ok=False, text="The episode is over.", terminal=True)
        if action not in ("press", "wait"):
            return Result(ok=False, text=f"{action!r} is not an action; use press or wait.")
        frames = int(params.get("frames", 4))
        if not 1 <= frames <= MAX_FRAMES_PER_ACTION:
            return Result(ok=False, text=f"frames must be 1 to {MAX_FRAMES_PER_ACTION}.")
        names = list(params.get("buttons", [])) if action == "press" else []
        unknown = [b for b in names if b not in self._index]
        if unknown:
            return Result(ok=False, text=f"No such button: {', '.join(unknown)}. Buttons: {', '.join(self.buttons)}.")
        act = np.zeros(len(self._env.buttons), dtype=np.int8)
        for b in names:
            act[self._index[b]] = 1
        for _ in range(frames):
            self._frame, rew, term, trunc, self._info = self._env.step(act)
            self.frames += 1
            self._reward_total += float(rew)
            self._terminated, self._truncated = bool(term), bool(trunc)
            if self._terminated or self._truncated:
                break
        self.step += 1
        self._shot = self._save_frame()
        return Result(ok=True, text=f"Pressed {'+'.join(names) or 'nothing'} for {frames} frames.",
                      fields={"frame": self._shot, "step": self.step}, artifacts=[self._shot], terminal=self.terminal)

    def close(self) -> None:
        self._env.close()

    # ------------------------------------------------------------ hidden (evaluator only)
    def ram_info(self) -> dict:
        """The integration's variables (for Mario: x position, lives, score...). Ground truth for checking a
        vision-built observer; never an input to a decision."""
        return dict(self._info) or dict(self._env.unwrapped.data.lookup_all())   # info is empty until the first step

    def snapshot(self) -> dict:
        return {"state": self._env.em.get_state(), "frame": self._frame.copy(), "info": dict(self._info),
                "step": self.step, "frames": self.frames, "reward_total": self._reward_total,
                "terminated": self._terminated, "truncated": self._truncated}

    def restore(self, snap: dict) -> None:
        self._env.em.set_state(snap["state"])
        self._frame, self._info = snap["frame"].copy(), dict(snap["info"])
        self.step, self.frames, self._reward_total = snap["step"], snap["frames"], snap["reward_total"]
        self._terminated, self._truncated = snap["terminated"], snap["truncated"]
        self._shot = self._save_frame()

    def reward_total(self) -> float:
        return self._reward_total


class PublicView(Environment):
    """What the decision path holds: observe/execute/reset/raw. No reward, RAM variables or snapshot.

    In one Python process this prevents accidental access, not a determined one; the hard seal is process
    separation (harness-spec §7.1)."""

    def __init__(self, env: RetroEnv):
        self._observe, self._execute, self._reset, self._raw = env.observe, env.execute, env.reset, env.raw
        self.goal = env.goal
        self.env_id = ENV_ID

    def reset(self, goal: str | None = None) -> None:
        self._reset(goal)

    def observe(self) -> Observation:
        return self._observe()

    def execute(self, action: str, params: dict) -> Result:
        return self._execute(action, params)

    def raw(self) -> dict:
        return copy.deepcopy(self._raw())


def hidden_literals(env: RetroEnv) -> list[str]:
    """Strings that would reveal hidden facts if they appeared in a decision state."""
    return ["reward", "reward_total", *env.ram_info()]   # the game's own variable names, whatever the game
