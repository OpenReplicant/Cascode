"""workflow.py: engine-free stages. Python or command, data in files, no shell, a minimal environment, hashes, caching."""
import json
import sys

from cascode.workflow import Stage, hash_path, run_stage, run_stages

WRITE = "import sys,pathlib; pathlib.Path(sys.argv[2]).write_text(pathlib.Path(sys.argv[1]).read_text().upper())"


def test_a_command_stage_reads_and_writes_files_and_leaves_a_record(tmp_path):
    (tmp_path / "in.txt").write_text("abc")
    s = Stage("upper", run=[sys.executable, "-c", WRITE, "{src}", "{dst}"], reads=["src"], writes=["dst"])
    rec = run_stage(s, {"src": tmp_path / "in.txt", "dst": tmp_path / "out.txt"}, tmp_path / "logs")
    assert rec["ok"] and (tmp_path / "out.txt").read_text() == "ABC" and rec["schema"] == "stage-run.v1" and rec["executor"] == "command"
    assert rec["inputs"]["src"] == hash_path(tmp_path / "in.txt") and rec["outputs"]["dst"] == hash_path(tmp_path / "out.txt")
    assert json.loads((tmp_path / "logs" / "stages.jsonl").read_text().splitlines()[0])["stage"] == "upper"


def test_a_python_stage_is_the_same_declaration(tmp_path):
    def upper(src, dst):
        dst.write_text(src.read_text().upper())
    (tmp_path / "in.txt").write_text("abc")
    rec = run_stage(Stage("upper", run=upper, reads=["src"], writes=["dst"]), {"src": tmp_path / "in.txt", "dst": tmp_path / "o.txt"}, tmp_path / "l")
    assert rec["ok"] and rec["executor"] == "python" and (tmp_path / "o.txt").read_text() == "ABC"


def test_unchanged_inputs_are_a_cache_hit_and_a_changed_input_runs_again(tmp_path):
    (tmp_path / "in.txt").write_text("abc")
    s = Stage("upper", run=[sys.executable, "-c", WRITE, "{src}", "{dst}"], reads=["src"], writes=["dst"])
    p = {"src": tmp_path / "in.txt", "dst": tmp_path / "out.txt"}
    assert not run_stage(s, p, tmp_path / "l")["cached"]
    assert run_stage(s, p, tmp_path / "l")["cached"]
    (tmp_path / "in.txt").write_text("xyz")
    assert not run_stage(s, p, tmp_path / "l")["cached"] and (tmp_path / "out.txt").read_text() == "XYZ"
    (tmp_path / "out.txt").write_text("tampered")
    assert not run_stage(s, p, tmp_path / "l")["cached"]                       # an output that no longer matches is rerun


def test_failures_say_why_and_a_pipeline_stops_at_the_first(tmp_path):
    (tmp_path / "in.txt").write_text("a")
    bad_exit = Stage("exit", run=[sys.executable, "-c", "raise SystemExit(3)"])
    slow = Stage("slow", run=[sys.executable, "-c", "import time; time.sleep(5)"], timeout=0.3)
    absent = Stage("absent", run=["no-such-executable-xyz"])
    assert run_stage(bad_exit, {}, tmp_path / "l")["error"] == "exit 3"
    assert "declared outputs missing" in run_stage(Stage("none", run=[sys.executable, "-c", "pass"], writes=["dst"]), {"dst": tmp_path / "x"}, tmp_path / "l")["error"]
    assert "timeout" in run_stage(slow, {}, tmp_path / "l")["error"]
    assert "FileNotFoundError" in run_stage(absent, {}, tmp_path / "l")["error"]
    assert "boom" in run_stage(Stage("py", run=lambda: (_ for _ in ()).throw(RuntimeError("boom"))), {}, tmp_path / "l")["error"]
    ran = run_stages([(bad_exit, {}), (Stage("never", run=lambda: None), {})], tmp_path / "l2")
    assert len(ran) == 1 and not ran[0]["ok"]


def test_no_shell_a_minimal_environment_and_large_output_does_not_block(tmp_path, monkeypatch):
    monkeypatch.setenv("SECRET_TOKEN", "hunter2")
    code = ("import os,sys,pathlib; pathlib.Path(sys.argv[1]).write_text(sys.argv[2] + '|' + str(os.environ.get('SECRET_TOKEN')) + '|' + os.environ.get('KEEP',''));"
            "sys.stdout.write('x' * 5_000_000)")
    s = Stage("env", run=[sys.executable, "-c", code, "{dst}", "{arg}"], writes=["dst"], env={"KEEP": "yes"})
    rec = run_stage(s, {"dst": tmp_path / "o.txt", "arg": "a; echo hacked $HOME"}, tmp_path / "l")
    assert rec["ok"] and (tmp_path / "o.txt").read_text() == "a; echo hacked $HOME|None|yes"      # literal text; the secret never arrived
    assert (tmp_path / "l").exists() and sum(f.stat().st_size for f in (tmp_path / "l").glob("*.out")) == 5_000_000


def test_a_stage_with_no_files_can_return_its_output_as_the_result(tmp_path):
    rec = run_stage(Stage("hi", run=[sys.executable, "-c", "print('hello')"], capture=100), {}, tmp_path / "l")
    assert rec["ok"] and rec["result"].strip() == "hello"
    assert run_stage(Stage("py", run=lambda: {"n": 3}, capture=100), {}, tmp_path / "l")["result"] == {"n": 3}
    assert "result" not in run_stage(Stage("quiet", run=[sys.executable, "-c", "print(1)"]), {}, tmp_path / "l")
