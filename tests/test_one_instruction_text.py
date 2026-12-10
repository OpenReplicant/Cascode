"""A skill's instructions are stored once and reach the decider (a judged run found a second, unread copy: an edit to it changed nothing)."""
import json
import tempfile
from pathlib import Path

import yaml

from cascode.core.decider import RecordedDecider
from cascode.serve import DecisionService
from cascode.skill.scaffold import write_skill

TEXT = "Urgent only for security. Zebra-marker-731."


def _skill(tmp_path):
    write_skill(tmp_path, "triage", "Decides urgent or routine.", TEXT,
                [{"name": "classify", "risk": "read", "options": True, "choose": "urgent or routine?"}])
    return tmp_path / "triage"


def test_the_text_is_stored_once(tmp_path):
    d = _skill(tmp_path)
    raw = (d / "system1.yaml").read_text()
    assert raw.count("Zebra-marker-731") == 1
    assert "Zebra-marker-731" in yaml.safe_load(raw)["x-cascode"]["instructions"]


def test_the_stored_text_reaches_the_decider(tmp_path):
    d = _skill(tmp_path)
    seen = []

    class Spy(RecordedDecider):
        def decide(self, state, questions):
            seen.append(json.dumps(state))
            return super().decide(state, questions)

    svc = DecisionService(d, tempfile.mkdtemp(), provider=Spy({}), arm="s1_only", calibration=None)
    try:
        svc.decide({"raw": {"situation": "my card is gone", "options": ["urgent", "routine"]}, "episode_id": "a"})
    except Exception:
        pass            # the spy's empty answers are not the point: what it was sent is
    assert seen and "Zebra-marker-731" in seen[0]
