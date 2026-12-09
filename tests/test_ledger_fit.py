"""fit_ledger: counts per situation and tier from graded run directories; ungraded and tierless steps are not counted;
a ledger written by the CLI is what a router reads."""
import json

from cascode.calibration.ledger import fit_ledger
from cascode.core import Ledger, SituationRouter


def _run(tmp_path, steps, labels):
    (tmp_path / "traces").mkdir()
    (tmp_path / "evaluator").mkdir()
    (tmp_path / "traces" / "r.json").write_text(json.dumps({"run_id": "r", "steps": steps}))
    (tmp_path / "evaluator" / "labels.jsonl").write_text("\n".join(
        json.dumps({"run_id": "r", "step": i, "source": "oracle", "label": l}) for i, l in enumerate(labels)))
    return tmp_path


def test_counts_by_situation_and_tier_and_skips_what_it_cannot_count(tmp_path):
    steps = [{"actor": "s1", "tier": "cache", "situation": "lookup"}, {"actor": "s1", "tier": "cache", "situation": "lookup"},
             {"actor": "s1", "tier": "decider", "situation": None}, {"actor": "s1"},
             {"actor": "s2", "tier": "cache"}, {"actor": "s1", "tier": "cache", "situation": "lookup"}]
    d = _run(tmp_path, steps, ["optimal", "wrong", "acceptable", "optimal", "optimal", "unknown"])
    led, seen = fit_ledger([d])
    assert led.counts == {"lookup": {"cache": [1, 1]}, "other": {"decider": [1, 0]}}
    assert seen == {"steps": 5, "counted": 3, "unknown": 1, "no_tier": 1}


def test_a_written_ledger_is_what_the_router_reads(tmp_path):
    led = Ledger({"other": {"cache": [40, 0]}})
    (tmp_path / "ledger.json").write_text(led.to_json())
    r = SituationRouter({"default": {"tiers": [{"name": "cache", "gated": True}, "decider"], "target_error": 0.1}},
                        Ledger.load(tmp_path / "ledger.json"))
    assert r({}) == ["cache", "decider"]
