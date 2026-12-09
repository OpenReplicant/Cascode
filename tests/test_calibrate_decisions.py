"""Calibration from a labelled-decision file (no run directory) and the held-back threshold bound
(harness-spec M9 step 3 items 9-10; format in docs/integrations/graphboard-answers.md "Formats")."""
import json
import random

import pytest

from cascode.calibration.fit import NEVER
from cascode.calibration.record import build, decisions_from_file, fold_of, held_back_bound
from cascode.cli import main
from cascode.contracts.models import BoundTo, Calibration

BOUND = {"binding": "systemone", "model": "local/flash", "config_version": 1, "config_sha256": "c" * 64,
         "observer_sha256": None, "skill_md_sha256": "s" * 64}


def _lines(n, rng, err=lambda s: 0.3 * (1 - s) ** 2, risk="read", source="human", docs=50):
    out = []
    for i in range(n):
        s = rng.random()
        out.append({"id": f"d{i}", "group": f"doc{i % docs}", "risk": risk, "label_source": source,
                    "label": "wrong" if rng.random() < err(s) else "optimal",
                    "scores": {"confidence": s, "p_choice": min(1.0, s + 0.01)}})
    return out


def _write(path, lines):
    path.write_text("".join(json.dumps(x) + "\n" for x in lines))
    return path


def test_cli_fits_a_bound_record_from_a_decisions_file(tmp_path, capsys):
    rng = random.Random(1)
    f = _write(tmp_path / "d.jsonl", _lines(4000, rng))
    b = tmp_path / "bound.json"
    b.write_text(json.dumps(BOUND))
    out = tmp_path / "calibration.json"
    assert main(["calibrate", "--decisions", str(f), "--bound-to", str(b), "--out", str(out)]) == 0
    cal = Calibration.model_validate_json(out.read_text())
    th = cal.thresholds["read"]
    assert cal.bound_to.model_dump() == {**BOUND, "cascade_hash": None} and cal.labels_from == ["human"] and cal.method == "isotonic"
    assert th.bound_from == "held_back" and th.held_back_n > 0
    assert th.value < NEVER and th.error_upper95 <= 0.10 and th.error_upper95_in_sample is not None
    assert json.loads(capsys.readouterr().out)["counts"]["rows"] == 4000


def test_held_back_bound_refuses_a_cut_off_found_by_scanning_noise():
    """Scores carry no information: scanning cut-offs in-sample can still find one that 'passes';
    the held-back bound does not, so nothing auto-runs."""
    rng = random.Random(3)
    rows = [{"group": f"g{i % 40}", "risk": "read", "wrong": rng.random() < 0.12,
             "scores": {"confidence": (s := rng.random()), "p_choice": s}} for i in range(1500)]
    cal = build(rows, BoundTo(**BOUND), targets={"read": 0.10})
    th = cal.thresholds["read"]
    assert th.value_in_sample is not None and th.error_upper95_in_sample <= 0.10   # the scan "passed"
    assert th.value == NEVER and th.coverage == 0.0 and th.error_upper95 > 0.10     # held back: refused


def test_folds_keep_each_group_together():
    rows = [{"group": f"doc{i % 7}"} for i in range(70)]
    by_group = {}
    for i, r in enumerate(rows):
        by_group.setdefault(r["group"], set()).add(fold_of(r, i))
    assert all(len(f) == 1 for f in by_group.values())
    assert held_back_bound([], "confidence", 0.1)["n"] == 0


def test_heldout_unknown_and_other_sources_are_skipped_and_counted(tmp_path):
    rng = random.Random(2)
    lines = _lines(10, rng)
    lines[0]["split"] = "heldout"
    lines[1]["label"] = "unknown"
    lines[2]["label_source"] = "oracle"
    rows, counts = decisions_from_file(_write(tmp_path / "d.jsonl", lines), source="human")
    assert counts == {"lines": 10, "unknown": 1, "heldout": 1, "other_source": 1, "rows": 7, "source": "human"}
    assert len(rows) == 7 and all(r["group"] for r in rows)


def test_mixed_sources_without_a_choice_and_bad_lines_are_refused(tmp_path):
    rng = random.Random(3)
    lines = _lines(4, rng)
    lines[0]["label_source"] = "oracle"
    with pytest.raises(ValueError, match="more than one label_source"):
        decisions_from_file(_write(tmp_path / "a.jsonl", lines))
    bad = _lines(2, rng)
    bad[1]["scores"] = {"confidence": 1.5}
    with pytest.raises(ValueError, match="line 2"):
        decisions_from_file(_write(tmp_path / "b.jsonl", bad))
    del bad[0]["risk"]
    with pytest.raises(ValueError, match="line 1"):
        decisions_from_file(_write(tmp_path / "c.jsonl", bad[:1]))


def test_p_choice_defaults_to_confidence(tmp_path):
    line = {"risk": "write", "label": "optimal", "label_source": "human", "scores": {"confidence": 0.8}}
    rows, _ = decisions_from_file(_write(tmp_path / "d.jsonl", [line]))
    assert rows[0]["scores"] == {"confidence": 0.8, "p_choice": 0.8}
