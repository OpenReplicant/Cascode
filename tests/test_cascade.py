"""Cascade (core/cascade.py): an ordered list of tiers, each a Decider that answers or passes."""
import pytest

from cascode.core import Cascade, DeciderError, Decision, Pass, RecordedDecider, build_cascade


class _Never:
    model = "never"
    def decide(self, state, questions):
        raise Pass()


def _answers(a):
    return RecordedDecider(lambda s, q: a, model="m/" + str(a))


def test_first_tier_that_answers_wins_and_is_named():
    c = Cascade([("cache", _Never()), ("decider", _answers({"x": 1}))])
    d = c.decide({}, {"q": {}})
    assert d.answers == {"x": 1} and d.tier == "decider"


def test_an_earlier_tier_answers_without_the_later_ones_being_asked():
    late = _answers({"x": 2})
    c = Cascade([("cache", _answers({"x": 1})), ("decider", late)])
    assert c.decide({}, {}).tier == "cache" and late.calls == []


def test_all_tiers_passing_is_a_decider_error():
    with pytest.raises(DeciderError):
        Cascade([("a", _Never()), ("b", _Never())]).decide({}, {})


def test_a_cascade_of_one_is_the_lone_decider():
    inner = _answers({"x": 1})
    d = Cascade([("decider", inner)]).decide({}, {})
    assert d.answers == {"x": 1} and d.model == inner.model


def test_learn_reaches_only_tiers_that_have_it_and_customer_yes_is_forwarded():
    seen = []

    class Learner(_Never):
        customer_yes = False
        def learn(self, state, questions, answers, source):
            seen.append(source)

    t = Learner()
    c = Cascade([("cache", t), ("decider", _answers({}))])
    c.learn({}, {}, {}, "s2")
    c.customer_yes = True
    assert seen == ["s2"] and t.customer_yes is True and c.customer_yes is True


def test_build_from_names_with_options_and_an_unknown_name_is_an_error():
    reg = {"decider": lambda **kw: _answers({"o": kw}), "cache": lambda **kw: _Never()}
    c = build_cascade(["cache", {"tier": "decider", "k": 3}], reg)
    assert [n for n, _ in c.tiers] == ["cache", "decider"] and c.decide({}, {}).answers == {"o": {"k": 3}}
    with pytest.raises(ValueError):
        build_cascade(["nope"], reg)
    with pytest.raises(ValueError):
        Cascade([("a", _Never()), ("a", _Never())])


def test_cascades_nest_and_the_tier_is_a_path():
    inner = Cascade([("cache", _Never()), ("knn", _answers({"x": 1}))])
    outer = Cascade([("rules", _Never()), ("fast", inner), ("model", _answers({"x": 2}))])
    d = outer.decide({}, {})
    assert d.answers == {"x": 1} and d.tier == "fast/knn"
    assert Cascade([("fast", Cascade([("cache", _Never())])), ("model", _answers({"x": 2}))]).decide({}, {}).tier == "model"   # an inner pass is a pass
