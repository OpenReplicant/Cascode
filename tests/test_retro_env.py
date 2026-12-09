"""RetroEnv (plan §6a): the emulator through pixels and buttons; nothing hidden leaks. Skipped without stable-retro or
the user's ROM (never committed; import it with `python -m stable_retro.import DIR`)."""
import json
import re

import pytest

retro = pytest.importorskip("stable_retro")

from cascode.envs.retro import PublicView, RetroEnv, hidden_literals, png_bytes  # noqa: E402

GAME = "SuperMarioBros-Nes-v0"
def _have_rom() -> bool:
    try:
        retro.data.get_romfile_path(GAME)
        return True
    except FileNotFoundError:
        return False


needs_rom = pytest.mark.skipif(not _have_rom(), reason="the user's ROM is not imported")


def test_png_is_valid():
    import numpy as np
    b = png_bytes(np.zeros((2, 3, 3), dtype=np.uint8))
    assert b[:8] == b"\x89PNG\r\n\x1a\n" and b.endswith(b"IEND\xaeB`\x82")


@needs_rom
def test_observation_is_pixels_and_buttons_only(tmp_path):
    env = RetroEnv(GAME, out_dir=tmp_path)
    obs = env.observe()
    assert obs.realtime and obs.artifacts and (tmp_path / obs.artifacts[0].rsplit("/", 1)[1]).exists()
    assert "RIGHT" in env.buttons and None not in env.buttons
    blob = json.dumps([obs.to_dict(), env.raw()])
    assert not any(re.search(rf"\b{re.escape(lit)}\b", blob) for lit in hidden_literals(env))   # whole words: "realtime" is a flag, not the game clock
    env.close()


@needs_rom
def test_press_moves_the_game_and_the_reward_stays_hidden(tmp_path):
    env = RetroEnv(GAME, out_dir=tmp_path)
    before = env.ram_info()["xscrollLo"]
    r = env.execute("press", {"buttons": ["RIGHT"], "frames": 60})
    assert r.ok and env.ram_info()["xscrollLo"] > before and env.reward_total() > 0
    view = PublicView(env)
    assert not hasattr(view, "reward_total") and not hasattr(view, "ram_info") and not hasattr(view, "snapshot")
    assert not env.execute("press", {"buttons": ["FIRE"], "frames": 1}).ok
    assert not env.execute("jump", {}).ok
    env.close()


@needs_rom
def test_snapshot_restore_is_exact(tmp_path):
    env = RetroEnv(GAME, out_dir=tmp_path)
    env.execute("press", {"buttons": ["RIGHT"], "frames": 20})
    snap = env.snapshot()
    env.execute("press", {"buttons": ["RIGHT", "A"], "frames": 30})
    a = (env.ram_info(), env.reward_total())
    env.restore(snap)
    env.execute("press", {"buttons": ["RIGHT", "A"], "frames": 30})
    assert (env.ram_info(), env.reward_total()) == a
    env.close()
