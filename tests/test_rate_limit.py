"""HTTP 429 is a wait, not a failure: the chat client waits (Retry-After, else 15 s rising to 60 s) without using up
its ordinary retries (bindings/chat_decision.py)."""
import httpx

from cascode.bindings import chat_decision
from cascode.bindings.chat_decision import ChatDecisionProvider


def test_429s_are_waited_out(monkeypatch):
    slept = []
    monkeypatch.setattr(chat_decision.time, "sleep", slept.append)
    replies = iter([429] * 6 + [200])

    def handler(request):
        code = next(replies)
        if code == 429:
            return httpx.Response(429, headers={"retry-after": "20"}, text="Too Many Requests")
        return httpx.Response(200, json={"choices": [{"message": {"content": "{}"}}]})

    p = ChatDecisionProvider("m", "k", url="http://x/v1/chat/completions", retries=1,
                             client=httpx.Client(transport=httpx.MockTransport(handler)))
    d, _ms = p._post([{"role": "user", "content": "hi"}])
    assert d["choices"] and len(slept) == 6 and slept[0] == 20.0 and max(slept) == 60.0


def test_cached_prompt_tokens_are_recorded():
    def handler(request):
        return httpx.Response(200, json={"choices": [{"message": {"content": "{}"}}], "usage": {
            "prompt_tokens": 1000, "completion_tokens": 5, "prompt_tokens_details": {"cached_tokens": 900}}})

    p = ChatDecisionProvider("m", "k", url="http://x/v1/chat/completions",
                             client=httpx.Client(transport=httpx.MockTransport(handler)))
    _content, usage, *_ = p.complete([{"role": "user", "content": "hi"}])
    assert usage["cached_input_tokens"] == 900 and usage["input_tokens"] == 1000
