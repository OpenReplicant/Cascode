"""Every skill in the skill standard v0.1 (the Elixir line's) passes the Agent Skills validator, skills-ref."""
from pathlib import Path

import pytest
from skills_ref.validator import validate

ROOT = Path(__file__).resolve().parents[1]
SKILLS = sorted(p.parent for d in ("priv/skills", "test/fixtures/skills") for p in (ROOT / d).glob("*/SKILL.md"))


def test_there_are_skills():
    assert len(SKILLS) == 7


@pytest.mark.parametrize("skill", SKILLS, ids=lambda p: p.name)
def test_valid(skill):
    assert validate(skill) == []
