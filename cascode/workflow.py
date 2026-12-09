"""Stages: the outer loop's unit of work, engine-free (s1-specs/stages.md).

A stage is a name, something to run, and the *parameters* that are paths it reads and writes. The data goes in files, never
over stdio, so a stage can be a Python function, any command (an executable, a CLI, a script in another language) or later an
HTTP call, and every engine (Prefect, DBOS, a shell script, Morphogen's loop) can run the same declaration.

    fit = Stage("fit-ledger", run=["cascode", "ledger", "{runs}", "--out", "{out}"], reads=["runs"], writes=["out"])
    rec = run_stage(fit, {"runs": "runs/x", "out": "ledger.json"}, log_dir="logs")      # -> a stage-run.v1 record

- A command is an argv list with `{param}` substitution: no shell, so a value with `;` or `$` is just text. It gets a minimal
  environment (PATH and what the stage declares in `env`), a timeout, and its stdout and stderr go to log files.
- Success is exit code 0 (or no exception) and every declared output existing. Outputs are optional: a stage that only prints can
  set `capture` and its stdout (or a Python stage's return value) comes back in the record as `result`. Anything else is a failure with the reason.
- The record holds content hashes of every input and output, so a stage whose definition and inputs are unchanged and whose
  outputs still match is skipped (`cached`): a retry or a replay is safe. Stages must be idempotent.
- The record is a JSON line (`stage-run.v1`): provenance for graphboard and Morphogen, which read files, never import this.
"""
from __future__ import annotations

import hashlib
import json
import os
import subprocess
import time
import traceback
from dataclasses import dataclass, field
from pathlib import Path
from typing import Callable

SCHEMA = "stage-run.v1"


@dataclass
class Stage:
    name: str
    run: Callable | list[str]          # a function taking the parameters as keywords, or an argv template
    reads: list[str] = field(default_factory=list)       # names of parameters whose values are input paths
    writes: list[str] = field(default_factory=list)      # names of parameters whose values are output paths
    timeout: float = 600.0
    env: dict = field(default_factory=dict)              # extra environment for a command (the only thing besides PATH)
    capture: int = 0           # keep up to this many bytes of a command's stdout (or a Python stage's return value) as `result`

    def definition_hash(self) -> str:
        what = self.run if isinstance(self.run, list) else f"{getattr(self.run, '__module__', '')}.{getattr(self.run, '__qualname__', '')}"
        return hashlib.sha256(json.dumps([self.name, what, self.reads, self.writes, sorted(self.env)], default=str).encode()).hexdigest()[:16]


def hash_path(path) -> str | None:
    """Content hash of a file, or of a folder (its relative paths and file hashes, sorted); None when missing."""
    p = Path(path)
    if p.is_file():
        return hashlib.sha256(p.read_bytes()).hexdigest()
    if p.is_dir():
        h = hashlib.sha256()
        for f in sorted(x for x in p.rglob("*") if x.is_file()):
            h.update(str(f.relative_to(p)).encode() + b"\0" + hashlib.sha256(f.read_bytes()).digest())
        return h.hexdigest()
    return None


def _jsonable(value) -> bool:
    try:
        json.dumps(value)
        return True
    except (TypeError, ValueError):
        return False


def _records(log_dir: Path) -> list[dict]:
    f = log_dir / "stages.jsonl"
    return [json.loads(l) for l in f.read_text().splitlines() if l.strip()] if f.is_file() else []


def run_stage(stage: Stage, params: dict, log_dir: str | Path, use_cache: bool = True) -> dict:
    log_dir = Path(log_dir)
    log_dir.mkdir(parents=True, exist_ok=True)
    inputs = {n: hash_path(params[n]) for n in stage.reads}
    key = stage.definition_hash()
    if use_cache:
        for rec in reversed(_records(log_dir)):
            if rec["stage"] == stage.name and rec["definition"] == key and rec["ok"]:
                if rec["inputs"] == inputs and all(hash_path(params[n]) == rec["outputs"].get(n) for n in stage.writes):
                    return {**rec, "cached": True}
                break
    t0 = time.time()
    rec = {"schema": SCHEMA, "stage": stage.name, "definition": key, "executor": "command" if isinstance(stage.run, list) else "python",
           "started": t0, "inputs": inputs, "ok": False, "error": "", "cached": False, "logs": {}}
    try:
        if isinstance(stage.run, list):
            argv = [part.format(**{k: str(v) for k, v in params.items()}) for part in stage.run]
            stem = log_dir / f"{stage.name}-{int(t0)}"
            rec["logs"] = {"stdout": str(stem) + ".out", "stderr": str(stem) + ".err"}
            env = {"PATH": os.environ.get("PATH", ""), **{k: str(v) for k, v in stage.env.items()}}
            with open(rec["logs"]["stdout"], "wb") as out, open(rec["logs"]["stderr"], "wb") as err:
                done = subprocess.run(argv, shell=False, env=env, stdout=out, stderr=err, timeout=stage.timeout)
            rec["exit"] = done.returncode
            if done.returncode != 0:
                rec["error"] = f"exit {done.returncode}"
            elif stage.capture:
                with open(rec["logs"]["stdout"], "rb") as f:
                    rec["result"] = f.read(stage.capture).decode(errors="replace")
        else:
            value = stage.run(**params)
            if stage.capture and value is not None:
                rec["result"] = value if _jsonable(value) else str(value)[: stage.capture]
    except subprocess.TimeoutExpired:
        rec["error"] = f"timeout after {stage.timeout}s"
    except (OSError, KeyError, IndexError, ValueError) as exc:        # a missing executable, a missing parameter, a bad template
        rec["error"] = f"{type(exc).__name__}: {exc}"
    except Exception:                                                  # noqa: BLE001  a stage's own error is a failure, not a crash
        rec["error"] = traceback.format_exc(limit=3)
    outputs = {n: hash_path(params[n]) for n in stage.writes}
    missing = [n for n, h in outputs.items() if h is None]
    if not rec["error"] and missing:
        rec["error"] = "declared outputs missing: " + ", ".join(missing)
    rec.update(outputs=outputs, ok=not rec["error"], seconds=round(time.time() - t0, 3))
    with open(log_dir / "stages.jsonl", "a") as f:
        f.write(json.dumps(rec, sort_keys=True) + "\n")
    return rec


def run_stages(steps: list[tuple[Stage, dict]], log_dir: str | Path, use_cache: bool = True) -> list[dict]:
    """A plain pipeline: in order, stopping at the first failure. Any engine may call the same stages itself."""
    out = []
    for stage, params in steps:
        out.append(run_stage(stage, params, log_dir, use_cache))
        if not out[-1]["ok"]:
            break
    return out
