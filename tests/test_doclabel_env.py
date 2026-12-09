"""Document-labelling environment (2026-12-06): neutral files in, one span per episode, gold sealed."""
import json

import pytest

from cascode.contracts.hidden import find_forbidden
from cascode.envs import doclabel as dl
from cascode.evaluator.labeler import DocLabelLabeler
from cascode.experiment.envkit import for_skill
from cascode.experiment.runner import run_arm
from cascode.skill.loader import load


def _write(tmp_path, docs, gold, types=None):
    c = tmp_path / "corpus.jsonl"
    c.write_text("".join(json.dumps(d) + "\n" for d in docs))
    g = tmp_path / "gold.jsonl"
    g.write_text("".join(json.dumps(x) + "\n" for x in gold))
    o = tmp_path / "ontology.json"
    o.write_text(json.dumps({"types": types or {"actor": "who acts", "activity": "what is done"}}))
    return c, o, g


@pytest.fixture
def files(tmp_path, monkeypatch):
    def use(docs, gold, types=None):
        c, o, g = _write(tmp_path, docs, gold, types)
        monkeypatch.setenv("CASCODE_DOCLABEL_CORPUS", str(c))
        monkeypatch.setenv("CASCODE_DOCLABEL_ONTOLOGY", str(o))
        monkeypatch.setenv("CASCODE_DOCLABEL_GOLD", str(g))
    return use


def test_the_bundled_sample_loads_and_every_seed_has_an_answer():
    items = dl.corpus_items()
    assert len(items) == 23 and items[0]["span"] == "clerk"
    answers = {dl.DocLabelEnv(s).gold() for s in range(len(items))}
    assert answers == {"actor", "activity", "data", "system", dl.NONE}


def test_gold_matching_prefers_exact_then_containment(files):
    line = "The clerk receives the order form."
    files([{"doc_id": "d", "lines": [line], "candidates": [
        {"id": "a", "line": 0, "start": 4, "end": 9},                     # "clerk": exact
        {"id": "b", "line": 0, "start": 10, "end": 33},                   # "receives the order form": exact
        {"id": "c", "line": 0, "start": 23, "end": 33},                   # "order form": inside b's gold span
        {"id": "d", "line": 0, "start": 0, "end": 9},                     # "The clerk": contains "clerk"
        {"id": "e", "line": 0, "start": 0, "end": 3}]}],                  # "The": no gold
          [{"doc_id": "d", "line": 0, "start": 4, "end": 9, "type": "actor"},
           {"doc_id": "d", "line": 0, "start": 10, "end": 33, "type": "activity"}])
    assert [dl.DocLabelEnv(s).gold() for s in range(5)] == ["actor", "activity", "activity", "actor", dl.NONE]


def test_bad_files_are_refused_with_the_line(files):
    files([{"doc_id": "d", "lines": ["abc"], "candidates": [{"id": "x", "line": 0, "start": 1, "end": 9}]}], [])
    with pytest.raises(dl.FormatError, match="outside the line"):
        dl.corpus_items()
    files([{"doc_id": "d", "lines": ["abc"], "candidates": [{"id": "x", "line": 0, "start": 0, "end": 2, "text": "zz"}]}], [])
    with pytest.raises(dl.FormatError, match="!= line"):
        dl.corpus_items()
    files([{"doc_id": "d", "lines": ["abc"], "candidates": []}], [], types={dl.NONE: "reserved"})
    with pytest.raises(dl.FormatError, match="ontology"):
        dl.ontology()


def test_the_decision_path_never_sees_gold():
    env = dl.DocLabelEnv(0)
    view = dl.PublicView(env)
    assert not hasattr(view, "gold") and not hasattr(view, "goal_met")
    obs = view.observe()
    assert find_forbidden({"raw": view.raw(), "fields": obs.fields, "candidates": obs.candidates}) == []
    assert {"actor", dl.NONE} <= set(obs.candidates["types"]) and obs.fields["span"] == "clerk"
    # a type outside the ontology is refused; the span stays open
    assert not view.execute("set_type", {"type": "person"}).ok and not env.terminal
    assert view.execute("set_type", {"type": "actor"}).terminal and env.goal_met() and env.reward_total() == 1.0


def test_labeler_judges_the_answer_against_gold():
    def trace(seed, action, params):
        return {"run_id": f"r{seed}", "episode": {"seed": seed, "env_id": "doclabel"},
                "steps": [{"action": action, "params": params, "verdict": "run"}]}
    lab = DocLabelLabeler()
    assert lab.label_trace(trace(0, "set_type", {"type": "actor"}))[0].label == "optimal"
    assert lab.label_trace(trace(0, "set_type", {"type": "data"}))[0].label == "wrong"
    assert lab.label_trace(trace(0, "set_type", {"type": dl.NONE}))[0].label == "wrong"
    assert lab.label_trace(trace(0, "escalate", {}))[0].label == "acceptable"
    none_seed = next(s for s in range(23) if dl.DocLabelEnv(s).gold() == dl.NONE)
    assert lab.label_trace(trace(none_seed, "set_type", {"type": dl.NONE}))[0].label == "optimal"


def test_profile_and_all_arms_with_the_oracle(tmp_path):
    skill = load("skills/doclabel")
    kit = for_skill(skill)
    assert kit.env_id == "doclabel" and kit.agent_stops is False and kit.stop_on_repeat is False
    for arm in ("s1_only", "s2_only", "pair_step", "pair_hint"):
        sm = run_arm(arm, list(range(23)), tmp_path / arm, skill_dir="skills/doclabel", calibration=None)
        assert all(c["ok"] for c in sm["contract_tests"]), sm["contract_tests"]
        assert sm["success"] == 23, (arm, sm["reasons"])


def test_morphogen_scorer_applies_the_same_matching_rule_as_the_environment(tmp_path):
    """The scorer is the judge's code (no harness import); it must give the environment's gold answer."""
    import importlib.util
    from pathlib import Path
    spec = importlib.util.spec_from_file_location("doclabel_score", "scripts/morphogen/doclabel_score.py")
    sc = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(sc)
    gold = sc.load_gold(Path("cascode/envs/doclabel_sample/gold.jsonl"))
    for it in dl.corpus_items():
        assert sc.gold_type(gold, it["doc_id"], it["line_no"], it["start"], it["end"]) == dl.gold_type(it)
