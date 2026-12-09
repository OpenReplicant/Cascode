"""Situations (core/situation.py), the exact cache (core/tiers.py), and a cascade that adapts: the same cache is skipped until
the ledger supports it in a situation, then System 2 is no longer called for what it already answered."""
import pytest

from cascode.core import Cascade, ExactCache, Gate, Ledger, Pass, RecordedDecider, SituationRouter
from cascode.core.situation import matches

from test_m2_pair import SKILL, SHIP_SEED, _episode, plan, refuse_at
from cascode.s2.client import ScriptedSystem2


def test_conditions_and_the_first_matching_situation_wins():
    state = {"observation": {"authenticated": True, "intent": "lookup", "n": 3}}
    assert matches(state, {"field": "observation.intent", "in": ["lookup", "status"]})
    assert matches(state, {"all": [{"field": "observation.authenticated", "eq": True}, {"field": "observation.n", "gt": 2}]})
    assert not matches(state, {"field": "observation.missing", "eq": 1})
    assert matches(state, {"not": {"field": "observation.missing", "exists": True}})
    r = SituationRouter({"situations": [
        {"name": "a", "when": {"field": "observation.intent", "eq": "lookup"}, "tiers": ["decider"]},
        {"name": "b", "when": {"field": "observation.authenticated", "eq": True}, "tiers": ["cache"]}],
        "default": {"tiers": ["decider"]}})
    assert r(state) == ["decider"] and r.last == "a"
    assert r({"observation": {}}) == ["decider"] and r.last == "other"


def test_a_gated_tier_needs_counted_evidence_in_that_situation():
    spec = {"default": {"tiers": [{"name": "cache", "gated": True}, "decider"], "target_error": 0.1, "min_n": 30}}
    led = Ledger()
    r = SituationRouter(spec, led)
    assert r({}) == ["decider"]                                   # no evidence: the cache is not asked
    for _ in range(29):
        led.add("other", "cache", True)
    assert r({}) == ["decider"]                                   # below min_n
    led.add("other", "cache", True)
    assert r({}) == ["decider"]                                   # 30 of 30 right: n is enough, the bound (0.114) is not
    for _ in range(10):
        led.add("other", "cache", True)
    assert r({}) == ["cache", "decider"]                          # 40 of 40: the bound (0.088) is within 0.1
    for _ in range(6):
        led.add("other", "cache", False)
    assert r({}) == ["decider"]                                   # errors come back: it switches off again


def test_the_cache_learns_only_from_trusted_sources_and_caps_confidence():
    c = ExactCache(max_confidence=0.85)
    state, qs = {"goal": "g", "observation": {"x": 1}}, {"next_action": {"type": "choice", "criteria": {"a": "", "b": ""}}}
    ans = {"next_action": {"type": "choice", "choice": "a", "confidence": 1.0, "probabilities": {"a": 1.0}}}
    c.learn(state, qs, ans, "s1")
    with pytest.raises(Pass):
        c.decide(state, qs)
    c.learn(state, qs, ans, "s2")
    d = c.decide(state, qs)
    assert d.answers["next_action"]["choice"] == "a" and d.answers["next_action"]["confidence"] == 0.85
    assert ans["next_action"]["confidence"] == 1.0                # the caller's answers are not changed
    with pytest.raises(Pass):
        c.decide({"goal": "g", "observation": {"x": 2}}, qs)


def _second_episode(ledger):
    """Episode 1 teaches the cache from System 2; episode 2 (same seed) runs with `ledger` deciding if it may answer."""
    p = plan(SHIP_SEED, SKILL.space)
    cache = ExactCache()
    spec = {"default": {"tiers": [{"name": "cache", "gated": True}, "decider"], "target_error": 0.1, "min_n": 30}}
    s2 = ScriptedSystem2(lambda pk, md: {"mode": "step", "action": p[2][0], "params": p[2][1], "why": "ok"})
    c1 = Cascade([("cache", cache), ("decider", RecordedDecider(refuse_at(2, p)))],
                 SituationRouter(spec, Ledger({"other": {"cache": [40, 0]}})))
    res1, env1 = _episode("pair_step", c1, s2)
    assert env1.goal_met() and len(s2.prompts) == 1 and len(cache.store) == 1
    s2b = ScriptedSystem2(lambda pk, md: {"mode": "step", "action": p[2][0], "params": p[2][1], "why": "ok"})
    c2 = Cascade([("cache", cache), ("decider", RecordedDecider(refuse_at(99, p)))], SituationRouter(spec, ledger))
    res2, env2 = _episode("pair_step", c2, s2b)
    return res2, env2, s2b


def test_with_evidence_system_2_is_not_called_again_for_what_it_already_answered():
    res, env, s2 = _second_episode(Ledger({"other": {"cache": [40, 0]}}))
    assert env.goal_met() and len(s2.prompts) == 0
    notes = [s["note"] for s in res.trace["steps"]]
    assert any("tier: cache (situation: other)" in n for n in notes)
    assert [s["actor"] for s in res.trace["steps"]].count("s2") == 0


def test_without_evidence_the_cache_is_skipped_and_the_refusal_goes_to_system_2_as_before():
    p = plan(SHIP_SEED, SKILL.space)
    cache = ExactCache()
    spec = {"default": {"tiers": [{"name": "cache", "gated": True}, "decider"], "target_error": 0.1, "min_n": 30}}
    s2 = ScriptedSystem2(lambda pk, md: {"mode": "step", "action": p[2][0], "params": p[2][1], "why": "ok"})
    c = Cascade([("cache", cache), ("decider", RecordedDecider(refuse_at(2, p)))], SituationRouter(spec, Ledger()))
    res, env = _episode("pair_step", c, s2)
    assert env.goal_met() and len(s2.prompts) == 1 and cache.hits == 0 and len(cache.store) == 1   # it learned, but was not asked
