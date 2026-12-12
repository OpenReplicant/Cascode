"""docs/tutorial.md, run as written: a plugin environment from its own package, a scaffolded skill, a noisy
System 1, labels, calibration, and the three test runs. Keeps the tutorial's claims true."""
import json
import sys
from pathlib import Path

import pytest

from cascode.cli import main
from cascode.experiment import envkit

EXAMPLE = Path(__file__).resolve().parents[1] / "examples" / "ticket-triage"
pytestmark = pytest.mark.slow


@pytest.fixture(scope="module")
def tutorial(tmp_path_factory):
    if "ticket-triage" not in envkit.available():          # not pip-installed: import it from the example folder
        sys.path.insert(0, str(EXAMPLE))
        if "ticket-triage" not in envkit.available():      # and register it for this process
            from ticket_triage import kit
            envkit.register("ticket-triage", kit)
    root = tmp_path_factory.mktemp("tutorial")
    with pytest.MonkeyPatch.context() as mp:     # the operator's key: `cascode calibrate` signs, `run` trusts the signed record
        mp.setenv("CASCODE_CALIBRATION_KEY", "tutorial-operator-key")
        return _tutorial(root)


def _tutorial(root):
    skill = root / "skills" / "ticket-router"
    assert main(["new-skill", "ticket-router", "--env", "ticket-triage", "--out", str(root / "skills"),
                 "--instructions", "Route each ticket to billing, shipping or account. A legal threat or a safety "
                                   "report goes to a person: escalate."]) == 0
    run = lambda *a: main(["run", "--skill", str(skill), "--policy", "noisy", *a])     # noqa: E731
    assert run("--arm", "s1_only", "--seeds", "0-199", "--out", str(root / "test-uncalibrated")) == 0
    assert run("--arm", "s1_only", "--seeds", "1000-4999", "--workers", "4", "--out", str(root / "dev")) == 0
    assert main(["label", "--skill", str(skill), str(root / "dev")]) == 0
    assert main(["calibrate", "--skill", str(skill), str(root / "dev")]) == 0
    assert run("--arm", "s1_only", "--seeds", "0-199", "--out", str(root / "test-calibrated")) == 0
    assert run("--arm", "pair_step", "--seeds", "0-199", "--out", str(root / "test-pair")) == 0
    return root


def wrong_routes(run_dir: Path) -> int:
    from ticket_triage import ticket
    n = 0
    for p in (run_dir / "traces").glob("*.json"):
        t = json.loads(p.read_text())
        team = ticket(t["episode"]["seed"])["category"]
        n += sum(s["action"] == "route" and s["verdict"] == "run" and s["params"].get("team") != team
                 for s in t["steps"])
    return n


def summary(run_dir: Path) -> dict:
    return json.loads((run_dir / "summary.json").read_text())


def test_the_scaffolded_skill_passes_its_contract_tests(tutorial):
    assert all(c["ok"] for c in summary(tutorial / "test-uncalibrated")["contract_tests"])


def test_uncalibrated_system1_routes_some_tickets_wrong(tutorial):
    assert wrong_routes(tutorial / "test-uncalibrated") > 0


def test_calibrated_system1_routes_none_wrong_and_hands_the_rest_over(tutorial):
    s = summary(tutorial / "test-calibrated")
    assert s["calibration"]["calibration_id"]
    assert wrong_routes(tutorial / "test-calibrated") == 0
    assert s["success"] < summary(tutorial / "test-uncalibrated")["success"]


def test_the_pair_recovers_success_without_wrong_routes(tutorial):
    pair, alone = summary(tutorial / "test-pair"), summary(tutorial / "test-uncalibrated")
    assert wrong_routes(tutorial / "test-pair") == 0
    assert pair["success"] > alone["success"]
