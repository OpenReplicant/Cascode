"""Run an untrusted `observer.py` in a child process speaking JSON lines (harness-spec §7.3).

M1 scope: `python -I` with an empty environment (no API keys), a temporary working directory,
resource limits (CPU seconds, address space, open files, no new processes, no file writes), an
audit hook that denies `open`, sockets, subprocesses and imports outside the allowlist, and a
per-call wall-clock limit. Network namespaces via `bwrap --unshare-net` are used when they work;
on a machine where they do not (e.g. Ubuntu with apparmor_restrict_unprivileged_userns=1) the
fallback is recorded in `isolation`. Best effort, not a security boundary (harness-spec §12).
The adversarial sandbox tests belong to M6.
"""
from __future__ import annotations

import functools
import hashlib
import json
import select
import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path

ALLOWED_IMPORTS = ("json", "math", "re", "itertools", "collections", "dataclasses", "typing")

_BOOT = r'''
import sys, json, resource
cpu, mem = int(sys.argv[1]), int(sys.argv[2])
resource.setrlimit(resource.RLIMIT_CPU, (cpu, cpu))
resource.setrlimit(resource.RLIMIT_AS, (mem, mem))
resource.setrlimit(resource.RLIMIT_FSIZE, (0, 0))
resource.setrlimit(resource.RLIMIT_NPROC, (0, 0))
ALLOW = tuple(sys.argv[3].split(","))
for m in ALLOW:
    __import__(m)
src = json.loads(sys.stdin.readline())["source"]
code = compile(src, "observer.py", "exec")
resource.setrlimit(resource.RLIMIT_NOFILE, (4, 4))
_DENY_PREFIX = ("socket.", "subprocess.", "os.exec", "os.spawn", "os.posix_spawn", "os.fork", "os.system",
                "os.kill", "os.remove", "os.rename", "os.mkdir", "os.rmdir", "shutil.", "ctypes.", "urllib.")
def _hook(event, args):
    if event == "open" or event.startswith(_DENY_PREFIX):
        raise PermissionError(f"sandbox: {event} denied")
    if event == "import" and args[0].split(".")[0] not in ALLOW and args[0] not in sys.builtin_module_names:
        raise PermissionError(f"sandbox: import {args[0]} denied")
sys.addaudithook(_hook)
ns = {"__name__": "observer", "__builtins__": __builtins__}
try:
    exec(code, ns)
    observe = ns["observe"]
    sys.stdout.write(json.dumps({"ok": True, "ready": True}) + "\n")
except BaseException as e:
    sys.stdout.write(json.dumps({"ok": False, "error": f"load: {type(e).__name__}: {e}"}) + "\n")
    sys.stdout.flush()
    raise SystemExit(1)
sys.stdout.flush()
for line in sys.stdin:
    req = json.loads(line)
    try:
        out = {"ok": True, "obs": observe(req["raw"], req["goal"], req["prev"])}
        text = json.dumps(out)
    except BaseException as e:
        text = json.dumps({"ok": False, "error": f"{type(e).__name__}: {e}"})
    sys.stdout.write(text + "\n")
    sys.stdout.flush()
'''


class ObserverError(RuntimeError):
    pass


@functools.lru_cache(maxsize=1)
def _bwrap_prefix() -> tuple[str, ...]:
    exe = shutil.which("bwrap")
    if not exe:
        return ()
    prefix = (exe, "--ro-bind", "/", "/", "--dev", "/dev", "--proc", "/proc", "--tmpfs", "/tmp",
              "--unshare-net", "--die-with-parent", "--")
    try:
        ok = subprocess.run([*prefix, sys.executable, "-I", "-c", "pass"], capture_output=True, timeout=10,
                            env={}).returncode == 0
    except (OSError, subprocess.SubprocessError):
        ok = False
    return prefix if ok else ()


class SandboxedObserver:
    """`observe(raw, goal, prev) -> dict` in a child process. One process serves many calls."""

    def __init__(self, path: str | Path, *, call_timeout_s: float = 0.5, cpu_seconds: int = 10,
                 memory_bytes: int = 512 * 1024 * 1024, name: str = "observer"):
        self.path = Path(path)
        self.source = self.path.read_text()
        self.sha256 = hashlib.sha256(self.source.encode()).hexdigest()
        self.name = name
        self.call_timeout_s = call_timeout_s
        self.cpu_seconds = cpu_seconds
        self.memory_bytes = memory_bytes
        self._proc: subprocess.Popen | None = None
        self._tmp: tempfile.TemporaryDirectory | None = None
        self.isolation = ("bwrap-unshare-net+" if _bwrap_prefix() else "") + "rlimits+audit-hook"
        self.max_call_ms = 0.0

    @property
    def ref(self) -> dict:
        return {"name": self.name, "version": self.sha256[:12], "sha256": self.sha256}

    def _start(self) -> None:
        self._tmp = tempfile.TemporaryDirectory(prefix="cascode-observer-")
        cmd = [*_bwrap_prefix(), sys.executable, "-I", "-c", _BOOT, str(self.cpu_seconds), str(self.memory_bytes),
               ",".join(ALLOWED_IMPORTS)]
        self._proc = subprocess.Popen(cmd, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                                      cwd=self._tmp.name, env={}, text=True, bufsize=1)
        self._proc.stdin.write(json.dumps({"source": self.source}) + "\n")
        self._proc.stdin.flush()
        ready = self._read(timeout=10.0)
        if not ready.get("ok"):
            self.close()
            raise ObserverError(ready.get("error", "observer failed to load"))

    def _read(self, timeout: float) -> dict:
        assert self._proc and self._proc.stdout
        r, _, _ = select.select([self._proc.stdout], [], [], timeout)
        if not r:
            self.close()
            raise ObserverError(f"observer exceeded {timeout * 1000:.0f} ms")
        line = self._proc.stdout.readline()
        if not line:
            code = self._proc.poll()
            self.close()
            raise ObserverError(f"observer process ended (exit {code})")
        return json.loads(line)

    def __call__(self, raw: dict, goal: str, prev: dict | None) -> dict:
        if self._proc is None or self._proc.poll() is not None:
            self._start()
        t0 = time.perf_counter()
        try:
            self._proc.stdin.write(json.dumps({"raw": raw, "goal": goal, "prev": prev}) + "\n")
            self._proc.stdin.flush()
        except (BrokenPipeError, OSError) as exc:
            self.close()
            raise ObserverError(f"observer pipe: {exc}") from exc
        resp = self._read(self.call_timeout_s)
        self.max_call_ms = max(self.max_call_ms, (time.perf_counter() - t0) * 1000)
        if not resp.get("ok"):
            raise ObserverError(resp.get("error", "observer failed"))
        out = resp.get("obs")
        if not isinstance(out, dict):
            raise ObserverError(f"observer returned {type(out).__name__}, not an Observation dict")
        return out

    def close(self) -> None:
        if self._proc is not None:
            try:
                self._proc.kill()
                self._proc.wait(timeout=5)
            except (OSError, subprocess.SubprocessError):
                pass
            for f in (self._proc.stdin, self._proc.stdout):
                try:
                    f and f.close()
                except OSError:
                    pass
            self._proc = None
        if self._tmp is not None:
            self._tmp.cleanup()
            self._tmp = None

    def __enter__(self):
        return self

    def __exit__(self, *exc):
        self.close()

    def __del__(self):
        try:
            self.close()
        except Exception:  # noqa: BLE001
            pass


__all__ = ["ALLOWED_IMPORTS", "ObserverError", "SandboxedObserver"]
