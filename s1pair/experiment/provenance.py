"""Where a run came from, written into its summary.json so a reported number traces back to code and command."""
from __future__ import annotations

import platform
import subprocess
import sys
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]


def _git(*args: str) -> str | None:
    try:
        r = subprocess.run(["git", "-C", str(ROOT), *args], capture_output=True, text=True, timeout=5)
    except (OSError, subprocess.SubprocessError):
        return None
    return r.stdout.strip() if r.returncode == 0 else None


def provenance(seeds: list[int] | None = None) -> dict:
    """The commit (and whether the tree had uncommitted changes), the command line, the seeds, and when."""
    status = _git("status", "--porcelain", "--untracked-files=no")
    return {"commit": _git("rev-parse", "HEAD"), "dirty": bool(status) if status is not None else None,
            "argv": list(sys.argv), "seeds": _ranges(seeds) if seeds is not None else None,
            "python": platform.python_version(), "finished_at": time.strftime("%Y-%m-%dT%H:%M:%S%z")}


def _ranges(seeds: list[int]) -> str:
    """[0, 1, 2, 5] -> "0-2,5", the form --seeds takes."""
    out, s = [], sorted(set(seeds))
    i = 0
    while i < len(s):
        j = i
        while j + 1 < len(s) and s[j + 1] == s[j] + 1:
            j += 1
        out.append(str(s[i]) if i == j else f"{s[i]}-{s[j]}")
        i = j + 1
    return ",".join(out)
