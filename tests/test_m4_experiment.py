"""M4 offline acceptance (harness-spec §11): the full arm × threshold grid on 20 seeds with recorded
providers produces report.json, the markdown table and curve.csv with every column filled."""
import csv
import json

from cascode.cli import main
from cascode.experiment.grid import COLUMNS, mcnemar

GRID = "0.3,0.4,0.5,0.6,0.7,0.8,0.9,0.95"


def test_offline_grid_writes_a_complete_report(tmp_path):
    out = tmp_path / "exp"
    assert main(["experiment", "--seeds", "0-19", "--grid", GRID, "--workers", "4", "--out", str(out)]) == 0
    rep = json.loads((out / "report.json").read_text())
    rows = list(csv.DictReader((out / "curve.csv").open()))
    assert len(rows) == len(rep["rows"]) == 4 * 8
    assert {(r["arm"], float(r["threshold"])) for r in rows} == {
        (a, float(t)) for a in ("s1_only", "s2_only", "pair_step", "pair_hint") for t in GRID.split(",")}
    for r in rows:
        assert list(r) == COLUMNS and all(v not in ("", None) for v in r.values())
        assert int(r["episodes"]) == 20
    md = (out / "report.md").read_text()
    assert md.count("\n| s1_only |") == 8 and "McNemar" in md
    s1 = {float(r["threshold"]): float(r["success_rate"]) for r in rows if r["arm"] == "s1_only"}
    assert s1[0.95] < s1[0.5]                      # the noisy System 1 refuses more as the threshold rises
    assert all(int(r["s2_calls_per_episode"] == "0.0") for r in rows if r["arm"] == "s1_only")
    assert len({json.dumps(r, sort_keys=True) for r in rep["rows"] if r["arm"] == "s2_only"} ) == 8   # one run, 8 rows
    assert len(rep["mcnemar"]) == 8 * 2 * 2


def test_mcnemar_exact():
    a = {i: i < 10 for i in range(20)}
    b = {i: False for i in range(20)}
    m = mcnemar(a, b)
    assert (m["only_a"], m["only_b"]) == (10, 0) and m["p"] == round(2 / 2 ** 10, 6)
    assert mcnemar(a, a)["p"] == 1.0


def test_epsilon_sweep_calibrates_each_point_from_dev_labels(tmp_path):
    dev = tmp_path / "dev"
    assert main(["run", "--arm", "s1_only", "--policy", "noisy", "--seeds", "1000-1199", "--workers", "4",
                 "--calibration", "none", "--out", str(dev)]) == 0
    assert main(["label", str(dev)]) == 0
    out = tmp_path / "eps"
    assert main(["experiment", "--arms", "s1_only,pair_step", "--seeds", "0-9", "--grid", "0.005,0.1",
                 "--calibrate-from", str(dev), "--min-labels", "100", "--workers", "4", "--out", str(out)]) == 0
    rep = json.loads((out / "report.json").read_text())
    cals = rep["meta"]["calibrations"]
    assert set(cals) == {"0.005", "0.1"} and rep["meta"]["sweep"] == "epsilon"
    strict, loose = cals["0.005"]["thresholds"], cals["0.1"]["thresholds"]
    assert all(strict[r]["value"] >= loose[r]["value"] for r in strict)   # a stricter target never lowers a threshold
    for arm in ("s1_only", "pair_step"):
        t = json.loads(next((out / arm / "eps0.005" / "traces").glob("*.json")).read_text())
        assert t["versions"]["calibration_id"] == cals["0.005"]["calibration_id"]
    rows = {(r["arm"], r["threshold"]): r for r in rep["rows"]}
    assert rows[("s1_only", 0.005)]["success_rate"] <= rows[("s1_only", 0.1)]["success_rate"]
    assert "ε 0.005" in (out / "report.md").read_text()
