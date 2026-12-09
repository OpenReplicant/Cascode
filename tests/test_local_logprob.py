"""B7 offline: llama-server replies mocked with httpx.MockTransport."""
import json

import httpx
from cascode.envs.order_desk_world import FixedOrderDesk as OrderWorkflow  # noqa: E402
from cascode.envs.order_desk_world import action_space as _od_space  # noqa: E402

from cascode.bindings.local_logprob import LocalLogprobProvider, _letter_probs


def test_letter_probs_merge_spaced_tokens_and_floor_missing_letters():
    ps = _letter_probs([{"token": " A", "logprob": -0.1}, {"token": "A", "logprob": -3.0},
                        {"token": "B", "logprob": -2.5}, {"token": "Hello", "logprob": -0.01}], 3)
    assert abs(sum(ps) - 1) < 1e-9 and ps[0] > ps[1] > ps[2] > 0


def test_decide_is_lazy_and_answers_only_what_the_gate_reads():
    space = _od_space()
    wf = OrderWorkflow("ship_cheapest")
    wf.reset("ship it")
    compiled = space.compile(wf.observe().candidates)
    seen = []

    def handler(req):
        body = json.loads(req.content)
        if req.url.path == "/apply-template":
            return httpx.Response(200, json={"prompt": "<t>" + body["messages"][1]["content"] + "</t>"})
        seen.append(body["prompt"])
        crit = list(compiled.questions["next_action"]["criteria"])
        # pick the letter for "pick_item" on the next_action question, "A" otherwise
        letter = "ABCDEFGHIJ"[crit.index("pick_item")] if "Options:\nA. " + crit[0] in body["prompt"] else "A"
        return httpx.Response(200, json={"completion_probabilities": [{"top_logprobs": [
            {"token": letter, "logprob": -0.05}, {"token": "Z", "logprob": -1}]}], "timings": {"prompt_n": 10}})

    p = LocalLogprobProvider("http://x", client=httpx.Client(transport=httpx.MockTransport(handler)))
    d = p.decide({"goal": "g"}, compiled.questions)
    assert d.answers["next_action"]["choice"] == "pick_item"
    assert set(d.answers) == {"next_action"} | {k for k in compiled.questions if k.startswith("pick_item__")}
    assert all(p.endswith("Answer:") for p in seen) and d.usage["input_tokens"] == 10 * len(seen)
    assert "goal_reached" in d.raw["skipped"]
