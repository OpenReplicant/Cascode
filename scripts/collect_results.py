"""Copy the small result files of finished runs from runs/ (gitignored, large) into results/ (tracked).

    .venv/bin/python scripts/collect_results.py            # every run that is not a smoke test
    .venv/bin/python scripts/collect_results.py RUN ...    # only these

Copies each run's summary.json, report.json, report.md and curve.csv (at any depth, never traces or episodes),
then rewrites results/README.md: one row per run with its arm, models, score and the commit it ran at.
Runs from before 2026-12-07 have no provenance in their summary; their commands are in the specs' Changes.
"""
from __future__ import annotations

import json
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
RUNS, RESULTS = ROOT / "runs", ROOT / "results"
KEEP = {"summary.json", "report.json", "report.md", "curve.csv"}


def is_smoke(name: str) -> bool:
    return "smoke" in name


def collect(run: Path) -> int:
    n = 0
    for f in run.rglob("*"):
        if f.is_file() and f.name in KEEP and "traces" not in f.parts and "episodes" not in f.parts:
            dest = RESULTS / run.name / f.relative_to(run)
            dest.parent.mkdir(parents=True, exist_ok=True)
            text = f.read_text(errors="replace")      # paths repo-relative, the home folder as ~
            dest.write_text(text.replace(str(ROOT) + "/", "").replace(str(Path.home()), "~"))
            n += 1
    if n == 0:                                      # a study with its own files (e.g. pet-calibration)
        for f in run.glob("*.json"):
            dest = RESULTS / run.name / f.name
            dest.parent.mkdir(parents=True, exist_ok=True)
            dest.write_text(f.read_text(errors="replace").replace(str(ROOT) + "/", "").replace(str(Path.home()), "~"))
            n += 1
    return n


def row(run: Path) -> str | None:
    p = run / "summary.json"
    if not p.exists():
        files = sorted(f.name for f in run.iterdir() if f.is_file() and f.name != "README.md")
        return f"| `{run.name}` | | | | | see {', '.join(f'`{x}`' for x in files)} | |" if files else None
    s = json.loads(p.read_text())
    score = f"{s.get('success')}/{s.get('episodes')}" if s.get("episodes") else f"{s.get('progress_pct', '')}% progress"
    prov = s.get("provenance") or {}
    commit = (prov.get("commit") or "")[:7] + (" (dirty)" if prov.get("dirty") else "") if prov else "before provenance"
    env = s.get("env_id") or ("order-desk" if "arm" in s else "babyai (BALROG's own agent loop)")       # env_id was added with BabyAI (M9)
    s1 = s.get("s1_model_id") or s.get("s1_model") or ""
    return (f"| `{run.name}` | {env} | {s.get('arm') or ''} | {s1} | "
            f"{s.get('s2_model') or ''} | {score} | {commit} |")


def main(argv: list[str]) -> int:
    names = argv or sorted(p.name for p in RUNS.iterdir() if p.is_dir() and not is_smoke(p.name))
    copied = sum(collect(RUNS / n) for n in names if (RUNS / n).is_dir())
    rows = [r for r in (row(p) for p in sorted(RESULTS.iterdir()) if p.is_dir()) if r]
    (RESULTS / "README.md").write_text(
        "# Results\n\nSmall result files of each finished run, copied from `runs/` (gitignored) by "
        "`scripts/collect_results.py`. Traces stay in `runs/`. How to rerun a result: `REPRODUCE.md`.\n\n"
        "| Run | Environment | Arm | System 1 | System 2 | Success | Commit |\n|---|---|---|---|---|---|---|\n"
        + "\n".join(rows) + "\n")
    print(f"{copied} files from {len(names)} runs into {RESULTS.relative_to(ROOT)}/")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
