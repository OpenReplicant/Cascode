"""Skill loader: a system1-skills v0 skill (SKILL.md + system1.yaml; cascode/skill/standard.py), its pins, staleness.

The reflex's text reaches the model only through `x-cascode.instructions`. The loader never compiles SKILL.md into
the instructions (skill-spec §5.2: no `--skills` on a System 1 skill).
"""
from __future__ import annotations

import hashlib
from dataclasses import dataclass, field
from pathlib import Path

from skills_ref.parser import parse_frontmatter
from skills_ref.validator import validate as skills_ref_validate
from ..core import ActionSpace, Config
from .triggers import Triggers


class StaleSkillError(RuntimeError):
    pass


def sha256_text_lf(data: bytes) -> str:
    """sha256 of the bytes with CRLF/CR normalised to LF (skill-spec §5.1)."""
    return hashlib.sha256(data.replace(b"\r\n", b"\n").replace(b"\r", b"\n")).hexdigest()


def sha256_file(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


@dataclass
class LoadedSkill:
    dir: Path
    name: str
    skill_md_path: Path
    skill_md_text: str
    skill_md_sha256: str
    frontmatter: dict
    validation_errors: list[str]
    manifest: dict
    manifest_sha256: str
    config: Config
    config_sha256: str
    space: ActionSpace
    triggers: Triggers | None
    cases: list[dict]
    observer_path: Path | None
    stale_reasons: list[str] = field(default_factory=list)
    triggers_path: Path | None = None
    format: str = "system1-skills v0"

    @property
    def calibration_path(self) -> Path:
        """Where the deployment's calibration record lives (not pinned)."""
        return self.dir / "calibration.json"

    @property
    def stale(self) -> bool:
        return bool(self.stale_reasons)

    @property
    def risk(self) -> dict[str, str]:
        return dict(self.manifest.get("risk") or {})

    def require_live_ok(self) -> None:
        """skill-spec §5.1: a stale reflex must not run live (shadow only)."""
        if self.stale:
            raise StaleSkillError(f"skill {self.name!r} is stale; refusing a live run: " + "; ".join(self.stale_reasons))
        if self.validation_errors:
            raise StaleSkillError(f"skill {self.name!r} fails skills-ref validation: {self.validation_errors}")

    def packet_skill(self) -> dict:
        return {"name": self.name, "skill_md_sha256": self.skill_md_sha256,
                "skill_md_path": str(self.skill_md_path), "stale": self.stale}

    def run_skill(self) -> dict:
        return {"name": self.name, "skill_md_sha256": self.skill_md_sha256, "manifest_sha256": self.manifest_sha256}


def load(skill_dir: str | Path) -> LoadedSkill:
    """A system1-skills v0 skill: SKILL.md + system1.yaml (cascode/skill/standard.py)."""
    skill_dir = Path(skill_dir).resolve()
    skill_md = skill_dir / "SKILL.md"
    raw = skill_md.read_bytes()
    text = raw.decode("utf-8")
    front, _ = parse_frontmatter(text)
    errors = skills_ref_validate(skill_dir)
    from . import standard
    if not standard.is_standard(skill_dir):
        raise ValueError(f"{skill_dir} has no system1.yaml: not a System 1 skill (system1-skills v0)")
    parts = standard.load_parts(skill_dir)
    space = parts["config"].space()
    if space is None:
        raise ValueError("system1.yaml declares no policies")
    mbytes = (skill_dir / standard.MANIFEST).read_bytes()
    return LoadedSkill(dir=skill_dir, name=str(front.get("name")), skill_md_path=skill_md, skill_md_text=text,
                       skill_md_sha256=sha256_text_lf(raw), frontmatter=front, validation_errors=list(errors),
                       manifest=parts["manifest"], manifest_sha256=hashlib.sha256(mbytes).hexdigest(),
                       config=parts["config"], config_sha256=hashlib.sha256(mbytes).hexdigest(), space=space,
                       triggers=parts["triggers"], cases=parts["cases"], observer_path=parts["observer_path"],
                       stale_reasons=parts["stale_reasons"], triggers_path=parts["triggers_path"])


