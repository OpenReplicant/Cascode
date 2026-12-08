"""Skill loader (skill-spec §3, §5): SKILL.md + system1/ assets, manifest hashes, staleness.

The reflex's text reaches the model only through `config.yaml: instructions`. The loader never
compiles SKILL.md into the instructions (skill-spec §5.2: no `--skills` on a System 1 skill).
"""
from __future__ import annotations

import hashlib
import json
from dataclasses import dataclass, field
from pathlib import Path

import yaml
from skills_ref.parser import parse_frontmatter
from skills_ref.validator import validate as skills_ref_validate
from ..core import ActionSpace, Config

from .triggers import Triggers

SPEC = "0-draft"
# files in system1/ that the manifest does not hash: itself (it cannot hold its own hash) and the
# two deployment-owned records (skill-spec §5.1)
UNHASHED = {"manifest.yaml", "ledger.jsonl", "calibration.json"}


class StaleSkillError(RuntimeError):
    pass


def sha256_text_lf(data: bytes) -> str:
    """sha256 of the bytes with CRLF/CR normalised to LF (skill-spec §5.1)."""
    return hashlib.sha256(data.replace(b"\r\n", b"\n").replace(b"\r", b"\n")).hexdigest()


def sha256_file(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def asset_files(system1: Path) -> list[str]:
    out = []
    for p in sorted(system1.rglob("*")):
        rel = p.relative_to(system1).as_posix()
        if p.is_file() and rel not in UNHASHED and "__pycache__" not in p.parts:
            out.append(rel)
    return out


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
    format: str = "s1pair"                      # or "system1-skills v0" (s1pair/skill/standard.py)

    @property
    def calibration_path(self) -> Path:
        """Where the deployment's calibration record lives (not hashed, not pinned)."""
        return self.dir / ("calibration.json" if self.format != "s1pair" else "system1/calibration.json")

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


def staleness(skill_dir: Path, manifest: dict, skill_md_sha: str) -> list[str]:
    reasons = []
    system1 = skill_dir / "system1"
    if manifest.get("spec") != SPEC:
        reasons.append(f"manifest spec {manifest.get('spec')!r} is not {SPEC!r}")
    if manifest.get("skill_md_sha256") != skill_md_sha:
        reasons.append("SKILL.md changed since the manifest was written")
    assets = manifest.get("assets") or {}
    for rel, meta in assets.items():
        p = system1 / rel
        if not p.is_file():
            reasons.append(f"asset {rel} is missing")
            continue
        if (meta or {}).get("sha256") != sha256_file(p):
            reasons.append(f"asset {rel} does not match its sha256")
        if (meta or {}).get("derived_from") != skill_md_sha:
            reasons.append(f"asset {rel} was derived from another SKILL.md")
    for rel in asset_files(system1):
        if rel not in assets:
            reasons.append(f"file system1/{rel} is not in the manifest")
    return reasons


def load(skill_dir: str | Path) -> LoadedSkill:
    """Either layout: ours (SKILL.md + system1/), or the system1-skills standard (SKILL.md + system1.yaml)."""
    skill_dir = Path(skill_dir).resolve()
    skill_md = skill_dir / "SKILL.md"
    raw = skill_md.read_bytes()
    text = raw.decode("utf-8")
    front, _ = parse_frontmatter(text)
    errors = skills_ref_validate(skill_dir)
    from . import standard
    if standard.is_standard(skill_dir):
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
                           stale_reasons=parts["stale_reasons"], triggers_path=parts["triggers_path"],
                           format="system1-skills v0")
    meta = front.get("metadata") or {}
    manifest_rel = meta.get("system1-manifest") or "system1/manifest.yaml"
    manifest_path = (skill_dir / manifest_rel).resolve()
    if skill_dir not in manifest_path.parents:
        raise ValueError(f"system1-manifest {manifest_rel!r} points outside the skill")
    manifest_bytes = manifest_path.read_bytes()
    manifest = yaml.safe_load(manifest_bytes) or {}
    system1 = manifest_path.parent
    md_sha = sha256_text_lf(raw)

    config_path = system1 / "config.yaml"
    config = Config.load(config_path)            # no skill_dirs: SKILL.md is never compiled in
    space = config.space()
    if space is None:
        raise ValueError("system1/config.yaml declares no actions")
    trig_path = system1 / "triggers.yaml"
    triggers = Triggers.from_dict(yaml.safe_load(trig_path.read_text())) if trig_path.is_file() else None
    cases_path = system1 / "evals" / "cases.jsonl"
    cases = [json.loads(line) for line in cases_path.read_text().splitlines() if line.strip()] \
        if cases_path.is_file() else []
    obs_path = system1 / "observer.py"
    return LoadedSkill(dir=skill_dir, name=str(front.get("name")), skill_md_path=skill_md, skill_md_text=text,
                       skill_md_sha256=md_sha, frontmatter=front, validation_errors=list(errors), manifest=manifest,
                       manifest_sha256=hashlib.sha256(manifest_bytes).hexdigest(), config=config,
                       config_sha256=sha256_file(config_path), space=space, triggers=triggers, cases=cases,
                       observer_path=obs_path if obs_path.is_file() else None,
                       stale_reasons=staleness(skill_dir, manifest, md_sha),
                       triggers_path=trig_path if trig_path.is_file() else None)


def write_manifest(skill_dir: str | Path, *, authors: dict[str, str], environments: list[dict], risk: dict[str, str],
                   decision: dict, extra: dict[str, dict] | None = None) -> Path:
    """Authoring helper: (re)write manifest.yaml with current hashes. Every asset gets
    derived_from = the current SKILL.md hash, so call it only after a real (re)distillation or a
    human review of every asset against SKILL.md; that is what the staleness rule relies on."""
    skill_dir = Path(skill_dir)
    system1 = skill_dir / "system1"
    md_sha = sha256_text_lf((skill_dir / "SKILL.md").read_bytes())
    assets = {}
    for rel in asset_files(system1):
        entry = {"sha256": sha256_file(system1 / rel), "derived_from": md_sha, "author": authors.get(rel, "human")}
        entry.update((extra or {}).get(rel, {}))
        assets[rel] = entry
    doc = {"spec": SPEC, "skill_md_sha256": md_sha, "assets": assets, "environments": environments,
           "risk": risk, "decision": decision}
    p = system1 / "manifest.yaml"
    p.write_text(yaml.safe_dump(doc, sort_keys=False, width=110))
    return p
