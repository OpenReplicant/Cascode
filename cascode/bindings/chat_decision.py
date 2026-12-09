"""Binding B6 [P]: a chat LLM prompted to answer the System 1 questions with probabilities.

Same contract as Jev's wire (`decide(state, questions) -> Decision`), different machinery: the
model reads the state and the typed questions as JSON and returns one JSON object of answers. Its
probabilities are self-reported, not a trained output distribution, so they are a weaker signal
than a decision model's; the harness records them all the same and the gate reads them as usual.

Normalisation (never silent; every repair is counted in `Decision.raw["repairs"]`):
- choice: probabilities restricted to the criteria keys and renormalised; an out-of-criteria
  `choice` becomes the argmax; `confidence` = probabilities[choice] (contracts §2.2).
- noul: clamped to [0, 1].
- a missing answer gets a uniform one (low confidence, so the gate refuses if it matters);
  a missing `next_action` or unparseable output after one retry raises ProviderError.
"""
from __future__ import annotations

import json
import re
import time

import httpx
from ..core import DeciderError as ProviderError
from ..core import Decision

OPENROUTER_CHAT = "https://openrouter.ai/api/v1/chat/completions"

SYSTEM = (
    "You are a decision model. You do not act, plan aloud, or write prose. You receive a state and a set "
    "of typed questions as JSON, and you answer every question with a probability distribution. "
    "Reply with exactly one JSON object and nothing else."
)

FORMAT = """Answer format: one JSON object with one entry per question key.
- type "choice": {"choice": "<one key of its criteria>", "probabilities": {"<every criteria key>": <p>, ...}} with probabilities summing to 1.
- type "noul": {"noul": <probability that the answer is yes, 0..1>}
- type "score": {"score": <index of the chosen level>, "probabilities": {"<level index>": <p>, ...}}
Probabilities are your honest belief: put mass on alternatives when you are unsure. Answer every key."""


def _extract_json(text: str) -> dict:
    text = re.sub(r"<think>.*?</think>", "", text or "", flags=re.S).strip()
    m = re.search(r"```(?:json)?\s*(\{.*\})\s*```", text, flags=re.S)
    if m:
        text = m.group(1)
    start = text.find("{")
    if start < 0:
        raise ValueError("no JSON object in the reply")
    # the first object (a model may write two, or text after it); raw newlines inside strings allowed
    obj, _end = json.JSONDecoder(strict=False).raw_decode(text[start:])
    if not isinstance(obj, dict):
        raise ValueError("reply is not a JSON object")
    return obj


def _num(v, default=0.0) -> float:
    try:
        x = float(v)
    except (TypeError, ValueError):
        return default
    return x if x == x else default   # NaN -> default


def normalise(questions: dict, raw: dict) -> tuple[dict, list[str]]:
    answers, repairs = {}, []
    for key, q in questions.items():
        a = raw.get(key)
        if not isinstance(a, dict):
            # a bare value is a common shortcut: "pick_item" or 0.9
            a = {"choice": a} if q["type"] == "choice" and isinstance(a, str) else \
                {"noul": a} if q["type"] == "noul" and isinstance(a, (int, float)) else None
            if a is None:
                repairs.append(f"{key}: missing")
        if q["type"] == "choice":
            crit = list(q["criteria"])
            probs_in = (a or {}).get("probabilities") or {}
            probs = {k: max(_num(probs_in.get(k)), 0.0) for k in crit} if isinstance(probs_in, dict) else {k: 0.0 for k in crit}
            choice = (a or {}).get("choice")
            total = sum(probs.values())
            if total <= 0:
                if choice in probs:
                    probs[choice] = 1.0
                    repairs.append(f"{key}: no probabilities, put 1.0 on the choice")
                else:
                    probs = {k: 1.0 / len(crit) for k in crit}
                total = sum(probs.values())
            elif abs(total - 1.0) > 0.01:
                repairs.append(f"{key}: probabilities summed to {total:.3f}")
            probs = {k: v / total for k, v in probs.items()}
            if choice not in probs:
                if a is not None:
                    repairs.append(f"{key}: choice {choice!r} not in criteria")
                choice = max(probs, key=probs.get)
            answers[key] = {"type": "choice", "choice": choice, "probabilities": probs, "confidence": probs[choice]}
        elif q["type"] == "noul":
            p = _num((a or {}).get("noul"), 0.5)
            if not 0.0 <= p <= 1.0:
                repairs.append(f"{key}: noul {p} clamped")
            answers[key] = {"type": "noul", "noul": min(max(p, 0.0), 1.0)}
        else:
            levels = q["criteria"]
            probs_in = (a or {}).get("probabilities") or {}
            probs = {str(i): max(_num(probs_in.get(str(i))), 0.0) for i in range(len(levels))}
            total = sum(probs.values()) or 1.0
            probs = {k: v / total for k, v in probs.items()} if sum(probs.values()) else \
                {str(i): 1 / len(levels) for i in range(len(levels))}
            top = max(probs, key=probs.get)
            answers[key] = {"type": "score", "score": int(top), "probabilities": probs,
                            "legend": {str(i): lv for i, lv in enumerate(levels)}, "confidence": probs[top]}
    return answers, repairs


class ChatDecisionProvider:
    binding = "B6"

    def __init__(self, model: str, api_key: str, *, url: str = OPENROUTER_CHAT, timeout: float = 300.0,
                 max_tokens: int = 8000, retries: int = 4, client: httpx.Client | None = None):
        self.model, self.url, self.max_tokens, self.retries = model, url, max_tokens, retries
        self.rate_waits = 8                 # HTTP 429 waits, on top of `retries`
        self.headers = {"authorization": f"Bearer {api_key}", "content-type": "application/json",
                        "X-Title": "cascode"}
        self._client = client or httpx.Client(timeout=timeout)
        self.calls = 0

    def _post(self, messages: list[dict]) -> tuple[dict, int]:
        body = {"model": self.model, "messages": messages, "max_tokens": self.max_tokens, "temperature": 0}
        delay, last, waits = 2.0, None, 0
        attempt = 0
        while attempt <= self.retries:
            attempt += 1
            t0 = time.time()
            try:
                r = self._client.post(self.url, json=body, headers=self.headers)
            except httpx.HTTPError as exc:
                last = ProviderError(f"{type(exc).__name__}: {exc}")
                time.sleep(delay)
                delay *= 2
                continue
            ms = int((time.time() - t0) * 1000)
            if r.status_code == 429 and waits < self.rate_waits:
                # a rate limit is a wait, not a failure: per-minute windows (NIM: 40/min) need longer than the
                # backoff below. Retry-After if given, else 15 s rising to 60 s; these waits do not use up retries
                last = ProviderError(f"HTTP 429: {r.text[:300]}", 429, r.text[:300])
                waits += 1
                attempt -= 1
                try:
                    pause = float(r.headers.get("retry-after") or 0)
                except ValueError:
                    pause = 0.0
                time.sleep(min(max(pause, 15.0 * waits), 60.0))
                continue
            if r.status_code == 429 or r.status_code >= 500:
                last = ProviderError(f"HTTP {r.status_code}: {r.text[:300]}", r.status_code, r.text[:300])
                time.sleep(delay)
                delay *= 2
                continue
            if r.status_code != 200:
                raise ProviderError(f"HTTP {r.status_code}: {r.text[:300]}", r.status_code, r.text[:300])
            d = r.json()
            if "error" in d or not d.get("choices"):
                last = ProviderError(f"provider error: {str(d.get('error') or d)[:300]}")
                time.sleep(delay)
                delay *= 2
                continue
            return d, ms
        raise last or ProviderError("no answer")

    def complete(self, messages: list[dict]) -> tuple[str, dict, str, str, int]:
        """One chat call -> (content, usage, served model, request id, latency_ms)."""
        d, ms = self._post(messages)
        u = d.get("usage") or {}
        usage = {"input_tokens": int(u.get("prompt_tokens") or 0), "output_tokens": int(u.get("completion_tokens") or 0),
                 "cost_usd": float(u["cost"]) if u.get("cost") is not None else None,
                 # prompt-cache hits (the user, 2026-12-08: watch cache hits and costs): OpenAI-style
                 # prompt_tokens_details.cached_tokens, or Anthropic-style cache_read_input_tokens
                 "cached_input_tokens": int((u.get("prompt_tokens_details") or {}).get("cached_tokens")
                                            or u.get("cache_read_input_tokens") or 0)}
        content = (d["choices"][0].get("message") or {}).get("content") or ""
        return content, usage, str(d.get("model") or self.model), str(d.get("id") or ""), ms

    def decide(self, state, questions: dict) -> Decision:
        self.calls += 1
        messages = [{"role": "system", "content": SYSTEM},
                    {"role": "user", "content": json.dumps({"state": state, "questions": questions}, ensure_ascii=False)
                     + "\n\n" + FORMAT}]
        usage_total = {"input_tokens": 0, "output_tokens": 0, "cost_usd": 0.0}
        latency, err = 0, None
        for attempt in range(2):
            content, usage, model, rid, ms = self.complete(messages)
            latency += ms
            for k in ("input_tokens", "output_tokens"):
                usage_total[k] += usage[k]
            usage_total["cost_usd"] += usage["cost_usd"] or 0.0
            try:
                raw = _extract_json(content)
            except (ValueError, json.JSONDecodeError) as exc:
                err = f"unparseable reply ({exc}): {content[:200]!r}"
                continue
            if "next_action" in questions and "next_action" not in raw:
                err = "reply has no next_action"
                continue
            answers, repairs = normalise(questions, raw)
            return Decision(answers=answers, usage=usage_total, model=model, request_id=rid, latency_ms=latency,
                            raw={"repairs": repairs, "attempts": attempt + 1})
        raise ProviderError(f"{self.model}: {err}")

    def close(self) -> None:
        self._client.close()
