"""Decider (modules.md §5): `decide(state, questions) -> Decision`, the System 1 slot.

`WireDecider` speaks the decision wire that the local `/v1/systemone` server and OpenRouter's
`/api/alpha/decisions` endpoint share: POST {model, state, questions}, reply {answers, usage, model, id}.
Retries 429, 529 and 5xx with exponential backoff. `RecordedDecider` answers from a script or a
function, for tests and offline runs.
"""
from __future__ import annotations

import time
from dataclasses import dataclass, field

from .util import estimate_tokens

USER_AGENT = "cascode"


class DeciderError(RuntimeError):
    def __init__(self, message: str, status: int | None = None, body: str = ""):
        super().__init__(message)
        self.status, self.body = status, body


@dataclass
class Decision:
    answers: dict
    usage: dict
    model: str
    request_id: str
    latency_ms: int
    raw: dict = field(default_factory=dict)
    situation: str = ""     # the situation a router recognised (core/situation.py)
    tier: str = ""          # which tier of a cascade answered (core/cascade.py); empty for a lone decider
    # The scores are a decision model's own, so a calibration fitted on that model's scores applies to them. A cache, a
    # kNN, Abstain and the rule tier set False: their numbers are capped copies or constants, and the calibrated gate
    # then judges them on the host's plain thresholds (2026-12-12: a cached answer capped at 0.85 ran a destructive
    # action through a fitted threshold below it).
    decider_scores: bool = True


class WireDecider:
    def __init__(self, base_url: str, path: str, api_key: str, model: str, headers: dict | None = None,
                 timeout: float = 30.0, retries: int = 4):
        import httpx
        self.url = base_url.rstrip("/") + path
        self.model, self.retries = model, retries
        self.headers = {"authorization": f"Bearer {api_key}", "content-type": "application/json",
                        "user-agent": USER_AGENT, **(headers or {})}
        self._client = httpx.Client(timeout=timeout)

    def decide(self, state, questions: dict) -> Decision:
        import httpx
        body = {"model": self.model, "state": state, "questions": questions}
        delay, last = 0.5, None
        for _ in range(self.retries + 1):
            t0 = time.time()
            try:
                r = self._client.post(self.url, json=body, headers=self.headers)
            except httpx.HTTPError as exc:
                last = DeciderError(f"{type(exc).__name__}: {exc}")
            else:
                ms = int((time.time() - t0) * 1000)
                if r.status_code in (429, 529) or r.status_code >= 500:
                    last = DeciderError(f"HTTP {r.status_code} from the decider", r.status_code, r.text[:500])
                elif r.status_code != 200:
                    raise DeciderError(f"HTTP {r.status_code} from the decider: {r.text[:500]}", r.status_code, r.text[:500])
                else:
                    d = r.json()
                    if not isinstance(d, dict) or "answers" not in d:
                        raise DeciderError(f"the decider answered without `answers`: {r.text[:300]}", 200, r.text[:300])
                    u = d.get("usage") or {}
                    return Decision(d["answers"], {"input_tokens": int(u.get("input_tokens") or 0),
                                                   "output_tokens": int(u.get("output_tokens") or 0)},
                                    str(d.get("model") or self.model), str(d.get("id") or ""), ms, d)
            time.sleep(delay)
            delay *= 2
        raise last or DeciderError("the decider did not answer")

    def close(self) -> None:
        self._client.close()


def openrouter_decider(api_key: str, model: str, **kw) -> WireDecider:
    """A decision model on OpenRouter's decisions endpoint."""
    return WireDecider("https://openrouter.ai", "/api/alpha/decisions", api_key, model,
                       headers={"X-Title": "cascode"}, **kw)


class RecordedDecider:
    """`script`: a list of answers dicts used in order, or a function (state, questions) -> answers."""

    def __init__(self, script, model: str = "recorded/s1"):
        self.script, self.model = script, model
        self.calls: list[tuple[object, dict]] = []

    def decide(self, state, questions: dict) -> Decision:
        self.calls.append((state, questions))
        if callable(self.script):
            answers = self.script(state, questions)
        elif self.script:
            answers = self.script.pop(0)
        else:
            raise DeciderError("the recorded script has no answers left")
        return Decision(answers, {"input_tokens": estimate_tokens({"state": state, "questions": questions}),
                                  "output_tokens": len(answers)},
                        self.model, f"rec-{len(self.calls)}", 1, {"answers": answers})

    def close(self) -> None:
        pass
