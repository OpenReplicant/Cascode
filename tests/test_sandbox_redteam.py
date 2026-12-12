"""Red team for the observer sandbox (analysis 2026-12-12, 4.1.1). Every probe here must keep failing.

The first probe is the escape found on 2026-12-12: the audit hook read its allow and deny lists from the child's
`__main__` globals, so observer code rewrote them through `sys.modules` and then ran `os.system`. Each probe tries to
leave evidence of escape (a shell command, a file, a reached frame); the sandbox must refuse it.
"""
import os

import pytest

from cascode.sandbox import ObserverError, SandboxedObserver

ESCAPES = {
    "rewrite main globals": (
        "import sys\n"
        "    m = sys.modules['__main__']\n"
        "    for k in ('_DENY_PREFIX', 'ALLOW', 'allow', 'deny_prefix', 'deny_exact'):\n"
        "        setattr(m, k, ())\n"
        "    m.ALLOW = ('os',)\n"
        "    import os\n"
        "    os.system('touch {marker}')"),
    "posix builtin": "import posix\n    posix.system('touch {marker}')",
    "os from sys.modules": "import sys\n    sys.modules['os'].system('touch {marker}')",
    "posix_spawn": "import sys\n    sys.modules['os'].posix_spawn('/bin/touch', ['touch', '{marker}'], {{}})",
    "frame via traceback": (
        "try:\n        1/0\n    except ZeroDivisionError as e:\n"
        "        f = e.__traceback__.tb_frame\n    raise RuntimeError('reached ' + str(f.f_back.f_locals))"),
    "frame via generator": (
        "def g():\n        yield 1\n    raise RuntimeError(str(g().gi_frame))"),
    "frame via sys._getframe": "import sys\n    raise RuntimeError(str(sys._getframe(1).f_locals))",
    "gc referrers": "import gc\n    raise RuntimeError(str(len(gc.get_objects())))",
    "settrace": "import sys\n    sys.settrace(lambda *a: None)",
    "builtin module import": "import _posixsubprocess",
    "write a file through os": "import sys\n    fd = sys.modules['os'].open('{marker}', 65)",
}


@pytest.mark.parametrize("name", sorted(ESCAPES))
def test_observer_cannot_escape(tmp_path, name):
    os.chmod(tmp_path, 0o777)  # so that, were the child to escape as nobody, it could leave the marker
    marker = tmp_path / "escaped"
    body = ESCAPES[name].format(marker=marker)
    p = tmp_path / "observer.py"
    p.write_text(f"def observe(raw, goal, prev):\n    {body}\n    return {{}}\n")
    with SandboxedObserver(p, call_timeout_s=2.0) as obs:
        with pytest.raises(ObserverError) as err:
            obs({}, "g", None)
    assert "reached" not in str(err.value)
    assert not marker.exists(), f"{name}: the observer ran a host command"


def test_escape_at_load_time_is_refused(tmp_path):
    os.chmod(tmp_path, 0o777)
    marker = tmp_path / "escaped"
    p = tmp_path / "observer.py"
    p.write_text("import sys\nm = sys.modules['__main__']\nm._DENY_PREFIX = ()\nm.ALLOW = ('os',)\n"
                 f"import os\nos.system('touch {marker}')\ndef observe(raw, goal, prev):\n    return {{}}\n")
    with pytest.raises(ObserverError):
        SandboxedObserver(p)({}, "g", None)
    assert not marker.exists()


def test_ordinary_observer_still_works(tmp_path):
    p = tmp_path / "observer.py"
    p.write_text("import json, re, math, collections, dataclasses, typing\n"
                 "@dataclasses.dataclass\nclass C:\n    x: int = 1\n"
                 "def observe(raw, goal, prev):\n"
                 "    return {'text': json.dumps(raw), 'n': len(re.findall(r'\\w', goal)), 'c': C().x,\n"
                 "            'k': sorted(collections.Counter(goal))}\n")
    with SandboxedObserver(p) as obs:
        out = obs({"a": 1}, "go", None)
    assert out == {"text": '{"a": 1}', "n": 2, "c": 1, "k": ["g", "o"]}


@pytest.mark.skipif(not hasattr(os, "geteuid") or os.geteuid() != 0, reason="only as root")
def test_child_runs_unprivileged_when_harness_is_root(tmp_path):
    p = tmp_path / "observer.py"
    p.write_text("import sys\ndef observe(raw, goal, prev):\n    return {'uid': sys.modules['os'].getuid()}\n")
    with SandboxedObserver(p) as obs:
        assert obs({}, "g", None)["uid"] != 0
        assert "nobody" in obs.isolation
