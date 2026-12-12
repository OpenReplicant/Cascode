"""compose.py: a cascade written as plain Python, described as data, loaded from a profile file."""
import pytest

from cascode.core import (Cascade, ExactCache, Ledger, Pass, RecordedDecider, SituationRouter, config_hash, describe, first,
                          guard, load_profile)


class _Never:
    model = "never"
    def decide(self, state, questions):
        raise Pass()


def _answers(a):
    return RecordedDecider(lambda s, q: a, model="m")


def test_first_names_tiers_by_keyword_in_order_and_guard_gates_a_tier():
    c = first(cache=_Never(), lookups=guard(lambda s: s["observation"].get("authenticated"), _answers({"x": 1})),
              model=_answers({"x": 2}))
    assert [n for n, _ in c.tiers] == ["cache", "lookups", "model"]
    assert c.decide({"observation": {"authenticated": True}}, {}).tier == "lookups"
    assert c.decide({"observation": {}}, {}).tier == "model"


def test_guard_passes_learning_on_and_a_router_can_be_given():
    seen = []

    class L(_Never):
        def learn(self, *a):
            seen.append(a[-1])
    c = first(router=SituationRouter({"default": {"tiers": ["a"]}}), a=guard(lambda s: True, L()), b=_answers({}))
    c.learn({}, {}, {}, "s2")
    assert seen == ["s2"] and c.router is not None


def test_describe_is_plain_data_and_the_hash_follows_the_composition():
    def authed(s):
        return True
    one = first(cache=ExactCache(), model=_answers({}))
    two = first(cache=ExactCache(), lookups=guard(authed, _Never()), model=_answers({}))
    d = describe(two)
    assert [t["name"] for t in d["first"]] == ["cache", "lookups", "model"] and d["first"][1]["guard"] == "authed"
    assert config_hash(one) == config_hash(first(cache=ExactCache(), model=_answers({}))) != config_hash(two)
    nested = first(fast=first(cache=ExactCache()), model=_answers({}))
    assert describe(nested)["first"][0]["first"][0]["tier"] == "ExactCache"
    r = first(router=SituationRouter({"situations": [{"name": "s", "when": {"field": "a", "eq": 1}, "tiers": [{"name": "cache", "gated": True}]}],
                                      "default": {"tiers": ["cache"]}}, Ledger()), cache=ExactCache())
    assert describe(r)["router"]["situations"][0]["tiers"] == [["cache", True]]


def test_a_profile_file_builds_the_cascade_and_a_bad_one_is_refused(tmp_path):
    good = tmp_path / "profile.py"
    good.write_text("from cascode.core import first, ExactCache\n\ndef cascade(env):\n    return first(cache=ExactCache(), model=env)\n")
    c = load_profile(good, _answers({"x": 1}))
    assert isinstance(c, Cascade) and c.decide({"goal": "g"}, {}).answers == {"x": 1}
    bad = tmp_path / "bad.py"
    bad.write_text("x = 1\n")
    with pytest.raises(ValueError):
        load_profile(bad)


def test_the_hash_tells_lambda_guards_and_tier_settings_apart():
    """Analysis 2026-12-12 §4.2.6: every lambda was described as "<lambda>" and a tier's settings were left out, so a
    calibration stayed bound after the cascade changed what it answers."""
    from cascode.core import MemoryStore, NearestCase

    def base(**kw):
        return first(lookups=guard(kw.get("check", lambda s: s.get("a") == 1), _Never()),
                     cache=ExactCache(**kw.get("cache", {})),
                     knn=NearestCase(MemoryStore(), kw.get("embed", lambda s: [1.0]), **kw.get("knn", {})),
                     model=_answers({}))
    h = config_hash(base())
    assert h == config_hash(base())                                          # stable: same code, same settings
    assert h != config_hash(base(check=lambda s: s.get("a") == 2))           # another lambda: another constant
    assert h != config_hash(base(check=lambda s: s.get("b") == 1))           # another lambda: another field
    assert h != config_hash(base(cache={"max_confidence": 0.95}))
    assert h != config_hash(base(cache={"sources": ("s2", "person", "s1")}))
    assert h != config_hash(base(knn={"k": 5}))
    assert h != config_hash(base(knn={"agree": 1}))
    assert h != config_hash(base(knn={"min_similarity": 0.5}))
    assert h != config_hash(base(embed=lambda s: [2.0]))
    def above(n):
        return lambda s: s["n"] > n
    assert config_hash(first(g=guard(above(1), _Never()))) != config_hash(first(g=guard(above(2), _Never())))   # closures
    import json
    json.dumps(describe(base()))                                              # still plain data for the trace
