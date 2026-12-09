"""The live bindings, exercised offline: B6 chat decision provider over a mocked HTTP transport, and
the s2_only arm with a scripted System 2 (oracle) and with a mocked OpenRouter System 2."""
import json

import httpx
import pytest
from cascode.core import DeciderError as ProviderError, Gate
from cascode.envs.order_desk_world import FixedOrderDesk as OrderWorkflow  # noqa: E402
from cascode.envs.order_desk_world import action_space as _od_space  # noqa: E402

from cascode.bindings.chat_decision import ChatDecisionProvider, normalise
from cascode.contracts import HandoffPacket, Run, find_forbidden
from cascode.envs import ENV_ID, PublicView, SeededOrderDesk
from cascode.envs.seeded_order_desk import hidden_literals, make_scenario
from cascode.evaluator.oracle import plan
from cascode.experiment.runner import DEFAULT_SKILL, run_arm
from cascode.loop.controller import EpisodeInfo, PairController
from cascode.s2.client import OpenRouterSystem2, ScriptedSystem2
from cascode.sandbox import SandboxedObserver
from cascode.skill.loader import load

SPACE = _od_space()


def _chat_reply(content, cost=0.0):
    return {"id": "gen-1", "model": "m:free", "choices": [{"message": {"content": content}}],
            "usage": {"prompt_tokens": 100, "completion_tokens": 50, "cost": cost}}


def _client(replies, seen=None):
    replies = list(replies)

    def handler(request):
        if seen is not None:
            seen.append(json.loads(request.content))
        r = replies.pop(0)
        return httpx.Response(r[0], json=r[1]) if isinstance(r, tuple) else httpx.Response(200, json=r)
    return httpx.Client(transport=httpx.MockTransport(handler))


QS = SPACE.compile({"carriers": ["post", "express"], "unpicked_items": ["mug"]}).questions


def test_b6_answers_every_question_and_normalises():
    reply = {"next_action": {"choice": "pick_item", "probabilities": {"pick_item": 8, "pack": 2}},
             "goal_reached": {"noul": 1.4}, "pick_item__item": "mug"}
    seen = []
    p = ChatDecisionProvider("m:free", "k", client=_client([_chat_reply("```json\n" + json.dumps(reply) + "\n```")], seen))
    d = p.decide({"goal": "g"}, QS)
    assert set(d.answers) == set(QS)
    na = d.answers["next_action"]
    assert na["choice"] == "pick_item" and na["confidence"] == pytest.approx(0.8)
    assert sum(na["probabilities"].values()) == pytest.approx(1.0) and set(na["probabilities"]) == set(QS["next_action"]["criteria"])
    assert d.answers["goal_reached"]["noul"] == 1.0
    assert d.answers["pick_item__item"]["confidence"] == 1.0
    assert d.usage == {"input_tokens": 100, "output_tokens": 50, "cost_usd": 0.0}
    assert any("summed" in r for r in d.raw["repairs"]) and any("missing" in r for r in d.raw["repairs"])
    assert seen[0]["model"] == "m:free" and seen[0]["temperature"] == 0


def test_b6_out_of_criteria_choice_becomes_argmax_and_is_counted():
    a, repairs = normalise({"x": {"type": "choice", "instructions": "", "criteria": {"a": "", "b": ""}}},
                           {"x": {"choice": "zzz", "probabilities": {"a": 0.3, "b": 0.7}}})
    assert a["x"]["choice"] == "b" and repairs


def test_b6_retries_once_then_raises_on_garbage_and_backs_off_on_429(monkeypatch):
    monkeypatch.setattr("time.sleep", lambda s: None)
    p = ChatDecisionProvider("m", "k", client=_client([(429, {"error": "slow"}), _chat_reply("no json"), _chat_reply("still no")]))
    with pytest.raises(ProviderError):
        p.decide({"goal": "g"}, QS)


def test_b6_drives_the_gate_end_to_end():
    """A refusing answer from a chat model is gated exactly like a decision model's."""
    reply = {"next_action": {"choice": "ship", "probabilities": {"ship": 0.4, "escalate": 0.6}}}
    p = ChatDecisionProvider("m", "k", client=_client([_chat_reply(json.dumps(reply))]))
    compiled = SPACE.compile({"carriers": ["post"]})
    d = p.decide({"goal": "g"}, compiled.questions)
    v = Gate(SPACE.gate).judge(d.answers, compiled, SPACE)
    assert v.kind == "refused" and v.weakest == pytest.approx(0.4)


# ------------------------------------------------------------------ s2_only

def test_s2_only_with_the_oracle_succeeds_on_all_100_seeds(tmp_path):
    summary = run_arm("s2_only", list(range(100)), tmp_path, workers=4)
    assert summary["success"] == 100 and summary["episodes"] == 100
    traces = [json.loads(p.read_text()) for p in (tmp_path / "traces").glob("*.json")]
    for t in traces:
        Run.model_validate(t)
        assert all(s["actor"] == "s2" and s["handoff_id"] for s in t["steps"])
        assert len(t["handoffs"]) == len(t["steps"]) and all(h["reason"] == "s2_only" for h in t["handoffs"])
        expect = "environment_terminal" if make_scenario(t["episode"]["seed"]).solvable else "s2_abandoned"
        assert t["reason"] == expect


def _s2_episode(system2, seed=2):
    skill = load(DEFAULT_SKILL)
    env = SeededOrderDesk(seed)
    with SandboxedObserver(skill.observer_path) as obs:
        ctl = PairController(skill.space, PublicView(env), None, arm="s2_only", system2=system2, observer=obs,
                             skill_md=skill.skill_md_text, gate=Gate(skill.space.gate))
        return ctl.run(env.goal, EpisodeInfo(run_id="r", env_id=ENV_ID, seed=seed, skill_packet=skill.packet_skill())), env


def test_s2_packet_has_full_skill_md_and_no_hidden_keys():
    s2 = ScriptedSystem2(lambda p, md: {"mode": "stop", "outcome": "abandon", "why": "x"})
    res, env = _s2_episode(s2)
    packet, md = s2.prompts[0]
    HandoffPacket.model_validate(packet)
    assert md == load(DEFAULT_SKILL).skill_md_text and "## When to stop and hand back" in md
    assert find_forbidden(packet, literals=hidden_literals(env)) == []
    assert res.run.reason == "s2_abandoned"


@pytest.mark.parametrize("decided,why", [
    ({"mode": "step", "action": "teleport", "params": {}}, "not in feasible"),
    ({"mode": "step", "action": "choose_carrier", "params": {"carrier": "Polar Parcel"}}, "not in"),
    ({"mode": "step", "action": "choose_carrier", "params": {}}, "missing param"),
    ({"mode": "hint", "hint": "try", "ttl_steps": 2, "why": ""}, "not allowed"),
    ({"mode": "dance"}, "HandoffResponse"),
])
def test_an_invalid_s2_response_ends_s2_invalid_without_retry(decided, why):
    s2 = ScriptedSystem2(lambda p, md: decided)
    res, env = _s2_episode(s2)
    assert (res.run.status, res.run.reason) == ("incomplete", "s2_invalid") and why in res.run.error
    assert len(s2.prompts) == 1 and res.trace["handoffs"][0]["valid"] is False
    assert env.order["status"] == "new"
    Run.model_validate(res.trace)


def test_openrouter_system2_parses_a_live_shaped_reply():
    seed = next(s for s in range(100) if make_scenario(s).family == "gift_cheapest")
    p = plan(seed, SPACE)
    replies = [_chat_reply("<think>hmm</think>" + json.dumps({"mode": "step", "action": a, "params": q, "why": "ok"}), cost=0.0)
               for a, q in p]
    s2 = OpenRouterSystem2("nvidia/x:free", "k", client=_client(replies))
    res, env = _s2_episode(s2, seed)
    assert res.run.reason == "environment_terminal" and env.goal_met()
    assert s2.last_prompt[0]["role"] == "system" and "SKILL.md" in s2.last_prompt[1]["content"]
    assert res.trace["cost"]["s2_usd"] == 0.0
