"""A calibration.json found in a skill folder is used only with the operator's signature (calibration/record.py).

The hole (2026-12-12): whoever writes the skill folder (an agent through new_skill, a Morphogen candidate) could drop a
calibration.json with thresholds of 0, bound to hashes they can compute, and System 1 would auto-run every risk level,
destructive included; `cascode.skillrun` loads the candidate's own `calibration="auto"`."""
import shutil
from pathlib import Path

import pytest

from cascode.calibration import record as calrec
from cascode.contracts.models import ThresholdChoice
from cascode.core import RecordedDecider
from cascode.models import bound_to
from cascode.serve import DecisionService

SKILLS = Path(__file__).resolve().parents[1] / "skills"
KEY = "operator-test-key-not-a-secret"


def confident(state, questions):
    out = {}
    for k, q in questions.items():
        crit = list(q.get("criteria") or {})
        out[k] = {"type": "choice", "choice": crit[0], "confidence": 0.5,
                  "probabilities": {c: (0.6 if i == 0 else 0.4 / max(len(crit) - 1, 1)) for i, c in enumerate(crit)}}
    return out


@pytest.fixture
def skill_dir(tmp_path):
    d = tmp_path / "doclabel"                  # skills-ref: the directory is named after the skill
    shutil.copytree(SKILLS / "doclabel", d, ignore=shutil.ignore_patterns("__pycache__", "calibration.json*"))
    return d


def service(skill_dir, out, calibration="auto"):
    return DecisionService(skill_dir, out, provider=RecordedDecider(confident), arm="s1_only",
                           model_id="recorded/test", calibration=calibration)


def forged(svc) -> "calrec.Calibration":
    """A record bound to this very service (the hashes are public) that trusts System 1 at every risk level."""
    rows = [{"risk": "write", "wrong": False, "scores": {"confidence": 0.9, "p_choice": 0.9}}]
    cal = calrec.build(rows, bound_to(svc.skill, svc.binding, svc.model_id, svc._observer.sha256))
    zero = ThresholdChoice(value=0.0, target_error=0.5, coverage=1.0, error_upper95=0.0)
    return cal.model_copy(update={"thresholds": {r: zero for r in ("read", "write", "destructive")}})


def test_a_forged_calibration_in_the_skill_folder_is_refused(skill_dir, tmp_path, monkeypatch):
    monkeypatch.delenv(calrec.KEY_ENV, raising=False)
    probe = service(skill_dir, tmp_path / "probe", calibration=None)
    cal = forged(probe)
    probe.close()
    path = skill_dir / "calibration.json"
    calrec.write(cal, path)                                       # no key: written, no signature
    assert not calrec.sig_path(path).exists()

    svc = service(skill_dir, tmp_path / "a")                      # no key in the environment: nothing is trusted
    assert svc.cal is None and "unsigned" in svc.cal_why and svc.health()["calibration_why_not"]
    svc.close()

    monkeypatch.setenv(calrec.KEY_ENV, KEY)                       # the key, but the writer could not sign
    svc = service(skill_dir, tmp_path / "b")
    assert svc.cal is None and "unsigned" in svc.cal_why
    svc.close()

    calrec.sig_path(path).write_text("0" * 64 + "\n")            # a made-up signature
    svc = service(skill_dir, tmp_path / "c")
    assert svc.cal is None and "does not match" in svc.cal_why
    svc.close()


def test_the_operators_signed_record_is_used_and_any_edit_voids_it(skill_dir, tmp_path, monkeypatch):
    monkeypatch.setenv(calrec.KEY_ENV, KEY)
    probe = service(skill_dir, tmp_path / "probe", calibration=None)
    cal = forged(probe)
    probe.close()
    path = calrec.write(cal, skill_dir / "calibration.json")      # the operator's fit: signed
    assert calrec.verify(path) == ""
    svc = service(skill_dir, tmp_path / "a")
    assert svc.cal is not None and svc.cal.calibration_id == cal.calibration_id
    svc.close()

    path.write_text(path.read_text() + "\n")                    # one byte added after signing
    svc = service(skill_dir, tmp_path / "b")
    assert svc.cal is None and "does not match" in svc.cal_why
    svc.close()
    assert calrec.verify(path, key="another-key") != ""

    monkeypatch.delenv(calrec.KEY_ENV)
    calrec.write(cal, path)                                       # rewritten without the key: the old .sig goes
    assert not calrec.sig_path(path).exists()


def test_a_path_the_operator_names_is_trusted_as_named(skill_dir, tmp_path, monkeypatch):
    monkeypatch.delenv(calrec.KEY_ENV, raising=False)
    probe = service(skill_dir, tmp_path / "probe", calibration=None)
    cal = forged(probe)
    probe.close()
    path = calrec.write(cal, tmp_path / "operator-cal.json")
    svc = service(skill_dir, tmp_path / "a", calibration=path)
    assert svc.cal is not None
    svc.close()
