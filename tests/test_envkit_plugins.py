"""Environments from outside the repo: registered in process, or declared by another package's entry point."""
import dataclasses
import hashlib
import json
import shutil
from pathlib import Path

import pytest

from s1pair.cli import main
from s1pair.experiment import envkit
from s1pair.experiment.envkit import EnvKit, available, get, register

SKILL = Path(__file__).resolve().parents[1] / "skills" / "order-desk"


def my_desk(sealed_path=None) -> EnvKit:
    """The order desk under another id, standing in for an environment someone else wrote."""
    kit = envkit.order_desk()
    return dataclasses.replace(kit, env_id="my-desk", sealed_path=sealed_path or kit.sealed_path)


class FakeEntryPoint:
    def __init__(self, name, value, target):
        self.name, self.value, self._target = name, value, target

    def load(self):
        return self._target


@pytest.fixture(autouse=True)
def clean(monkeypatch):
    monkeypatch.setattr(envkit, "_registered", {})
    monkeypatch.setattr(envkit, "_entry_points", lambda: {})


def test_builtins_are_listed():
    assert {"order-desk", "babyai", "doclabel"} <= set(available())


def test_the_builtins_own_entry_points_are_not_a_clash(monkeypatch):
    monkeypatch.setattr(envkit, "_entry_points", lambda: {
        "babyai": FakeEntryPoint("babyai", "s1pair.experiment.envkit:babyai", envkit.babyai)})
    assert available()["babyai"] == "builtin"


def test_register_in_process_and_refuse_a_clash():
    register("my-desk", my_desk)
    assert available()["my-desk"] == "registered"
    assert get("my-desk").env_id == "my-desk"
    with pytest.raises(ValueError, match="already registered"):
        register("my-desk", my_desk)
    with pytest.raises(ValueError, match="already registered"):
        register("order-desk", my_desk)


def test_an_entry_point_from_another_package_is_found_and_loaded(monkeypatch):
    monkeypatch.setattr(envkit, "_entry_points", lambda: {
        "my-desk": FakeEntryPoint("my-desk", "their_package.s1:kit", my_desk)})
    assert available()["my-desk"] == "their_package.s1:kit"
    assert get("my-desk").env_id == "my-desk"


def test_an_entry_point_may_not_take_a_builtin_id(monkeypatch):
    monkeypatch.setattr(envkit, "_entry_points", lambda: {
        "babyai": FakeEntryPoint("babyai", "their_package.s1:kit", my_desk)})
    with pytest.raises(ValueError, match="declared twice"):
        available()


def test_a_bad_factory_is_named():
    register("not-a-kit", lambda: object())
    with pytest.raises(TypeError, match="not an EnvKit"):
        get("not-a-kit")
    register("wrong-id", my_desk)
    with pytest.raises(ValueError, match="env_id='my-desk'"):
        get("wrong-id")


def test_unknown_environment_says_how_to_add_one():
    with pytest.raises(ValueError, match="s1pair.environments"):
        get("nowhere")


def test_a_skill_for_a_registered_environment_runs_end_to_end(tmp_path):
    skill = tmp_path / "order-desk"          # the standard: directory name = skill name
    shutil.copytree(SKILL, skill)
    manifest = skill / "system1" / "manifest.yaml"
    text = manifest.read_text().replace("- id: order-desk", "- id: my-desk")
    for name in ("triggers.yaml", "evals/cases.jsonl"):         # where the skill applies, and its eval cases
        f = skill / "system1" / name
        old = hashlib.sha256(f.read_bytes()).hexdigest()
        f.write_text(f.read_text().replace('"order-desk"', '"my-desk"'))
        text = text.replace(old, hashlib.sha256(f.read_bytes()).hexdigest())
    manifest.write_text(text)
    sealed = tmp_path / "my-desk.actions.json"                 # the host's sealed map for the new environment
    sealed.write_text((envkit.REPO / "sealed" / "order-desk.actions.json").read_text().replace(
        '"env_id": "order-desk"', '"env_id": "my-desk"'))
    register("my-desk", lambda: my_desk(sealed))
    out = tmp_path / "run"
    assert main(["run", "--arm", "s1_only", "--seeds", "0-9", "--policy", "perfect", "--skill", str(skill),
                 "--out", str(out)]) == 0
    summary = json.loads((out / "summary.json").read_text())
    assert summary["episodes"] == 10 and summary["env_id"] == "my-desk" and summary["success"] >= 1


def test_a_kit_whose_sealed_map_names_another_environment_is_refused(tmp_path, capsys):
    register("my-desk", my_desk)                               # still points at the order desk's sealed map
    skill = tmp_path / "order-desk"
    shutil.copytree(SKILL, skill)
    from s1pair.experiment.runner import gate_skill
    from s1pair.skill.loader import load
    with pytest.raises(ValueError, match="sealed map of 'order-desk'"):
        gate_skill(load(skill), None, json.loads(my_desk().sealed_path.read_text()), kit=get("my-desk"))


def test_new_skill_writes_a_valid_request_skill_and_refuses_without_actions(tmp_path, capsys):
    from s1pair.skill.loader import load
    assert main(["new-skill", "refund-check", "--out", str(tmp_path), "--action", "approve:write:approve the refund",
                 "--action", "deny:write"]) == 0
    skill = load(tmp_path / "refund-check")
    assert set(skill.space.actions) == {"approve", "deny"} and not skill.stale
    assert main(["new-skill", "empty", "--out", str(tmp_path)]) == 2
    assert "--action" in capsys.readouterr().err
