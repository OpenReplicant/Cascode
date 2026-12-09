"""The BALROG-faithful baseline matches BALROG's own code (prompt, history, reply handling)."""
import importlib.util
import random
from pathlib import Path

import pytest

pytest.importorskip("minigrid")

from cascode.experiment import balrog_naive as bn  # noqa: E402

BALROG = Path.home() / "user_data" / "envs" / "BALROG" / "balrog"


def _balrog_history_module():
    p = BALROG / "prompt_builder" / "history.py"
    if not p.is_file():
        pytest.skip("BALROG clone not found")
    spec = importlib.util.spec_from_file_location("balrog_history", p)
    m = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(m)
    return m


def test_instruction_prompt_is_balrogs():
    p = BALROG / "environments" / "babyai_text" / "__init__.py"
    if not p.is_file():
        pytest.skip("BALROG clone not found")
    src = p.read_text().replace("from .clean_lang_wrapper import BabyAITextCleanLangWrapper\n", "")
    ns: dict = {}
    exec(compile(src, str(p), "exec"), ns)
    for mission in ("pick up the green box", "go to the red ball after you pick up the blue key"):
        assert bn.instruction_prompt(mission) == ns["get_instruction_prompt"](None, mission=mission)
    assert bn.ACTIONS == ns["ACTIONS"]


def test_history_messages_equal_balrogs_prompt_builder():
    h = _balrog_history_module()
    rng = random.Random(1)
    for n in (0, 1, 5, 16, 17, 40):
        ours = bn.History("INSTRUCTIONS")
        theirs = h.HistoryPromptBuilder(max_text_history=16, max_image_history=0, system_prompt="INSTRUCTIONS")
        action = None
        for i in range(n + 1):
            if action:
                ours.act(action)
                theirs.update_action(action)
            text = f"obs {i} " + "x" * rng.randint(0, 5)
            ours.observe(text)
            theirs.update_observation({"text": {"long_term_context": text, "short_term_context": ""}})
            action = rng.choice(list(bn.ACTIONS))
        msgs = theirs.get_prompt()
        if msgs and msgs[-1].role == "user":       # what NaiveAgent.act appends
            msgs[-1].content += "\n\n" + bn.NAIVE_INSTRUCTION
        assert ours.messages() == [(m.role, m.content) for m in msgs], n


def test_observation_text_drops_you_see():
    assert bn.observation_text(["You see a wall 2 steps forward", "You carry a red key"]) == \
        "a wall 2 steps forward\nYou carry a red key"


def test_oracle_replies_win_and_garbage_defaults_with_feedback():
    from cascode.envs.babyai import ACTIONS
    from cascode.evaluator.babyai_oracle import plan
    names = {k: v[0] for k, v in ACTIONS.items()}
    queue = [names[a] for a in plan(0)]
    ep = bn.run_episode(0, lambda prompt: (queue.pop(0) + "\n", {}, 1))
    assert ep.success and ep.invalid == 0
    prompts = []

    def garbage(prompt):
        prompts.append(prompt)
        return "I think I should go forward!", {}, 1
    ep = bn.run_episode(1, garbage)
    assert ep.invalid == ep.steps and set(ep.actions) == {"go forward"}
    assert "Defaulted to action: go forward" in prompts[1] and prompts[0].startswith("[user]\nYou are an agent")
    assert ep.steps <= 64


def test_episodes_are_written_as_they_finish(tmp_path):
    out = tmp_path / "run"
    seen = []

    def generate(prompt):           # by the second episode's first call, the first episode is on disk
        if len(seen) == 1 and "[user]\nYou are an agent" in prompt and prompt.count("Observation") == 1:
            seen.append((out / "episodes.jsonl").read_text().count("\n"))
        elif not seen:
            seen.append(None)
        return "turn left", {}, 1
    s = bn.run([0, 1], out, generate, workers=1)
    assert seen[1] == 1 and s["episodes"] == 2
    assert (out / "episodes.jsonl").read_text().count("\n") == 2
