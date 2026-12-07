"""The artifact language and admission of scripts/s2_artifacts_eval.py (plan §2e). Offline."""
import importlib.util

import pytest

spec = importlib.util.spec_from_file_location("s2a", "scripts/s2_artifacts_eval.py")
m = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m)
TYPES = ["Actor", "Activity", "Activity Data", "not_an_entity"]


def item(span, line, gold, clf, pos="VERB", dep="ROOT", kind="verb", score=0.6):
    s = line.index(span)
    return {"span": span, "line": line, "start": s, "end": s + len(span), "gold": gold, "clf_type": clf,
            "clf_score": score, "situation": kind, "features": {"kind": kind, "pos": pos, "dep": dep, "head": span}}


def test_preconditions_lexicons_and_neighbours():
    lex, arts = m.parse_artifacts([
        {"kind": "lexicon", "name": "verbs", "words": ["Sends", "checks"]},
        {"kind": "rule", "when": {"pos": "VERB", "head_in": "@verbs", "prev_word_in": ["clerk"]}, "then": "Activity"},
        {"kind": "rule", "when": {"colour": "red"}, "then": "Activity"},
        {"kind": "rule", "when": {"head_in": "@nope"}, "then": "Activity"},
        {"kind": "rule", "when": {"pos": "VERB"}, "then": "Verb"},
        {"kind": "question", "text": "is it passed on?"}], TYPES)
    assert lex == {"verbs": ["sends", "checks"]}
    assert [a["status"] for a in arts] == ["lexicon", "proposed", "malformed", "malformed", "malformed", "malformed"]
    pred = arts[1]["_pred"]
    assert pred(m.view(item("checks", "The clerk checks it.", "Activity", "Actor")))
    assert not pred(m.view(item("checks", "She checks it.", "Activity", "Actor")))


def test_admission_needs_support_precision_and_a_change():
    _, (rule,) = m.parse_artifacts([{"kind": "rule", "when": {"pos": "VERB"}, "then": "Activity"}], TYPES)
    good = [item("checks", "A clerk checks it.", "Activity", "Actor")] * 40
    s = m.stats(rule, good)
    assert s["fired"] == 40 and s["wrong"] == 0 and s["net_gain"] == 40
    assert m.admit(rule, s, 0.10, 8) == (True, "admitted")
    assert m.admit(rule, m.stats(rule, good[:5]), 0.10, 8)[0] is False
    agree = [item("checks", "A clerk checks it.", "Activity", "Activity")] * 40
    assert m.admit(rule, m.stats(rule, agree), 0.10, 8) == (False, "never changes the classifier's answer")


def test_guard_admitted_only_where_the_classifier_is_mostly_wrong():
    _, (g,) = m.parse_artifacts([{"kind": "guard", "when": {"classifier_score_below": 0.5}}], TYPES)
    bad = [item("x", "a x b", "Actor", "Activity", score=0.3)] * 30
    assert m.admit(g, m.stats(g, bad), 0.10, 8)[0] is True
    mixed = bad[:10] + [item("x", "a x b", "Actor", "Actor", score=0.3)] * 20
    assert m.admit(g, m.stats(g, mixed), 0.10, 8)[0] is False
    assert m.wilson_lower(30, 30) > 0.85 and m.wilson_lower(0, 30) == pytest.approx(0.0, abs=1e-9)


def test_aliases_and_negation():
    _, (r,) = m.parse_artifacts([{"kind": "rule", "when": {"head": "checks", "next_word_not_in": ["it"]},
                                  "then": "Activity"}], TYPES)
    assert r["status"] == "proposed"
    assert not r["_pred"](m.view(item("checks", "A clerk checks it.", "Activity", "Actor")))
    assert r["_pred"](m.view(item("checks", "A clerk checks forms.", "Activity", "Actor")))
