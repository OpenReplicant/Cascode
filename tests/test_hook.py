"""The prompt hook, stage 1 (cascode/hook.py): skills and recent decisions as context, from files only."""
import io
import json

from cascode import hook


def test_lists_skills_and_recent_decisions_with_ids(tmp_path, monkeypatch):
    skills, state = tmp_path / "skills", tmp_path / ".cascode"
    (skills / "ticket-routing").mkdir(parents=True)
    (skills / "ticket-routing" / "SKILL.md").write_text("---\nname: ticket-routing\ndescription: Route a ticket.\n---\nx")
    (state / "ticket-routing" / "traces").mkdir(parents=True)
    trace = {"run_id": "serve-x-t1", "status": "completed", "serve": {"episode_id": "t1", "situation": "charged twice"},
             "steps": [{"action": "route", "params": {"choice": "billing"}, "actor": "s1"}]}
    (state / "ticket-routing" / "traces" / "serve-x-t1.json").write_text(json.dumps(trace))
    (tmp_path / ".mcp.json").write_text(json.dumps({"mcpServers": {"cascode": {
        "command": "cascode", "args": ["mcp", "--skills", str(skills), "--state", str(state)]}}}))
    monkeypatch.delenv("CASCODE_SKILLS", raising=False)
    monkeypatch.setattr("sys.stdin", io.StringIO(json.dumps({"cwd": str(tmp_path), "prompt": "those were right"})))
    out = io.StringIO()
    monkeypatch.setattr("sys.stdout", out)
    assert hook.main() == 0
    ctx = json.loads(out.getvalue())["hookSpecificOutput"]["additionalContext"]
    assert "ticket-routing: Route a ticket." in ctx
    assert "episode_id t1: 'charged twice' -> route (billing), by s1; no outcome yet" in ctx


def test_nothing_configured_prints_nothing(tmp_path, monkeypatch):
    monkeypatch.delenv("CASCODE_SKILLS", raising=False)
    monkeypatch.setattr("sys.stdin", io.StringIO(json.dumps({"cwd": str(tmp_path)})))
    out = io.StringIO()
    monkeypatch.setattr("sys.stdout", out)
    assert hook.main() == 0 and out.getvalue() == ""
