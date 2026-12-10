"""The plugin's prompt hook finds cascode portably and never breaks a session."""
import json
import os
import subprocess
from pathlib import Path

PLUGIN = Path(__file__).resolve().parent.parent / "plugin"
SCRIPT = PLUGIN / "hooks" / "run-hook.sh"


def _run(env_extra, tmp_path):
    env = {"PATH": "/usr/bin:/bin", **env_extra}
    return subprocess.run(["sh", str(SCRIPT)], input="{}", capture_output=True, text=True, env=env, cwd=tmp_path)


def test_hooks_json_uses_the_script():
    cmd = json.loads((PLUGIN / "hooks" / "hooks.json").read_text())["hooks"]["UserPromptSubmit"][0]["hooks"][0]["command"]
    assert "run-hook.sh" in cmd and "CLAUDE_PLUGIN_ROOT" in cmd


def test_license_is_mit():
    assert json.loads((PLUGIN / ".claude-plugin" / "plugin.json").read_text())["license"] == "MIT"


def test_cascode_bin_is_used(tmp_path):
    fake = tmp_path / "fake"
    fake.write_text("#!/bin/sh\necho \"ran $1\"\n")
    fake.chmod(0o755)
    r = _run({"CASCODE_BIN": str(fake)}, tmp_path)
    assert r.returncode == 0 and r.stdout.strip() == "ran hook"


def test_nothing_found_is_silent(tmp_path):
    # copy the script where no venv sits beside it
    d = tmp_path / "p" / "hooks"
    d.mkdir(parents=True)
    (d / "run-hook.sh").write_text(SCRIPT.read_text())
    r = subprocess.run(["/bin/sh", str(d / "run-hook.sh")], input="{}", capture_output=True, text=True,
                       env={"PATH": "/nonexistent"}, cwd=tmp_path)
    assert r.returncode == 0 and r.stdout == "" and r.stderr == ""
