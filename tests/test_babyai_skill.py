"""skills/babyai through the same gate and runner as the order desk (M9 step 2), offline."""
import json

import pytest

pytest.importorskip("minigrid")

from cascode.experiment import envkit  # noqa: E402
from cascode.experiment.runner import REPO, gate_skill, run_arm  # noqa: E402
from cascode.sandbox import SandboxedObserver  # noqa: E402
from cascode.skill.loader import load  # noqa: E402

SKILL = REPO / "skills" / "babyai"


def test_skill_is_fresh_and_passes_every_contract_test():
    skill = load(SKILL)
    assert not skill.stale and not skill.validation_errors, skill.stale_reasons
    kit = envkit.for_skill(skill)
    assert kit.env_id == "babyai" and not kit.stop_on_repeat
    with SandboxedObserver(skill.observer_path) as obs:
        checks = gate_skill(skill, obs, json.loads(kit.sealed_path.read_text()), kit=kit)
    assert all(c.ok for c in checks), [(c.n, c.detail) for c in checks if not c.ok]


def test_observer_restates_descriptions_as_fields():
    skill = load(SKILL)
    raw = {"mission": "open the yellow door", "step": 3, "max_steps": 128,
           "descriptions": ["You carry a yellow key", "You see a wall 2 steps right",
                            "You see a locked yellow door 2 steps left and 1 step forward"]}
    with SandboxedObserver(skill.observer_path) as obs:
        d = obs(raw, raw["mission"], None)
    f = d["fields"]
    assert f["carrying"] == "yellow key" and f["walls"] == {"right": 2}
    assert f["objects"] == [{"colour": "yellow", "type": "door", "right": -2, "forward": 1, "state": "locked"}]
    assert d["text"].startswith("Mission: open the yellow door\nYou carry a yellow key")


def test_offline_s2_only_with_the_scripted_oracle_reaches_reward(tmp_path):
    sm = run_arm("s2_only", [0, 1, 2], tmp_path, skill_dir=SKILL)
    assert sm["success"] == 3 and sm["env_id"] == "babyai" and sm["reward_mean"] > 0.5
    assert set(sm["success_by_kind"]) == {"goto", "pickup", "open"}


def test_s2_only_is_not_capped_by_the_handoff_budget(tmp_path):
    # shortest plans of 13 and 17 steps; every s2_only step is a handoff and the default budget is 10
    seeds = [4, 13]
    sm = run_arm("s2_only", seeds, tmp_path, skill_dir=SKILL)
    assert sm["success"] == len(seeds), sm["reasons"]
