"""B7: a local LLM as a decision model via next-token logprobs over option letters.

The technique of j-raghavan/s1-decision-model (README, HF card): render each question with lettered
options, end the prompt with "Answer:", take the logits of the option letters from one forward pass
and softmax them. No text is generated, so there is nothing to parse or repair. Here it runs against
llama.cpp's `llama-server` (`POST /completion` with `n_probs`), on any GGUF, untuned.

- choice: letters over `criteria` keys; probabilities = softmax over the letters' logprobs.
- noul:   A = yes, B = no; noul = P(A).
- score:  letters over the ordered levels.
Letters missing from the server's top-`n_probs` list get a floor (lowest seen logprob - 2), so the
distribution is renormalised over the options only and every option has some mass.

Prompt: the chat template (from the server's /apply-template) around state + question, then the
model turn prefilled with "Answer:". State comes first and is identical across a step's questions,
so llama-server's prompt cache reuses it: only the question tail is evaluated again.
No calibration is applied (raw probabilities; calibration is M3).
"""
from __future__ import annotations

import json
import math
import string
import time

import httpx
from systemone_harness import ProviderError
from systemone_harness.provider import Decision

LETTERS = string.ascii_uppercase
SYSTEM = ("You are the fast decision component of an agent. Read the state and answer the question by "
          "choosing exactly one option letter.")


def _options(q: dict) -> list[tuple[str, str]]:
    """(key, description) per option, in the order lettered."""
    if q["type"] == "choice":
        return [(k, str(v)) for k, v in q["criteria"].items()]
    if q["type"] == "noul":
        return [("yes", "Yes"), ("no", "No")]
    return [(str(i), str(lv)) for i, lv in enumerate(q["criteria"])]


def _letter_probs(top: list[dict], n: int) -> list[float]:
    want = LETTERS[:n]
    lp: dict[str, float] = {}
    for t in top:
        tok = str(t.get("token", "")).strip()
        v = t.get("logprob")
        if v is None and t.get("prob") is not None:
            v = math.log(max(float(t["prob"]), 1e-12))
        if tok in want and v is not None:
            lp[tok] = max(lp.get(tok, -1e9), float(v))      # " A" and "A" both count, best wins
    if not lp:
        return [1.0 / n] * n
    floor = min(lp.values()) - 2.0
    xs = [lp.get(L, floor) for L in want]
    m = max(xs)
    es = [math.exp(x - m) for x in xs]
    s = sum(es)
    return [e / s for e in es]


class LocalLogprobProvider:
    binding = "B7"

    def __init__(self, url: str = "http://127.0.0.1:8091", model: str = "local", *, n_probs: int = 20,
                 timeout: float = 600.0, client: httpx.Client | None = None):
        self.url, self.model, self.n_probs = url.rstrip("/"), model, n_probs
        self._client = client or httpx.Client(timeout=timeout)
        self.calls = 0

    def _template(self, user: str) -> str:
        r = self._client.post(f"{self.url}/apply-template",
                              json={"messages": [{"role": "system", "content": SYSTEM},
                                                 {"role": "user", "content": user}]})
        if r.status_code != 200:
            raise ProviderError(f"apply-template HTTP {r.status_code}: {r.text[:200]}")
        return r.json()["prompt"]

    def _ask(self, prompt: str) -> tuple[list[dict], int]:
        r = self._client.post(f"{self.url}/completion",
                              json={"prompt": prompt, "n_predict": 1, "temperature": 0, "n_probs": self.n_probs,
                                    "cache_prompt": True, "post_sampling_probs": False})
        if r.status_code != 200:
            raise ProviderError(f"HTTP {r.status_code}: {r.text[:200]}", r.status_code, r.text[:200])
        d = r.json()
        cp = d.get("completion_probabilities") or []
        if not cp:
            raise ProviderError("no completion_probabilities in reply")
        first = cp[0]
        top = first.get("top_logprobs") or first.get("probs") or []
        evaluated = int((d.get("timings") or {}).get("prompt_n") or d.get("tokens_evaluated") or 0)
        return top, evaluated

    def _answer(self, state_text: str, key: str, q: dict) -> tuple[dict, int]:
        opts = _options(q)
        if len(opts) > len(LETTERS):
            raise ProviderError(f"{key}: {len(opts)} options; at most {len(LETTERS)}")
        lines = "\n".join(f"{LETTERS[i]}. {k}: {desc}" if q["type"] == "choice" else f"{LETTERS[i]}. {desc}"
                          for i, (k, desc) in enumerate(opts))
        user = (f"State:\n{state_text}\n\nQuestion: {q.get('instructions', '')}\n\nOptions:\n{lines}\n\n"
                f"Reply with one letter.")
        top, n_eval = self._ask(self._template(user) + "Answer:")
        ps = _letter_probs(top, len(opts))
        if q["type"] == "noul":
            return {"type": "noul", "noul": ps[0]}, n_eval
        probs = {k: p for (k, _), p in zip(opts, ps)}
        best = max(probs, key=probs.get)
        if q["type"] == "choice":
            return {"type": "choice", "choice": best, "probabilities": probs, "confidence": probs[best]}, n_eval
        return {"type": "score", "score": int(best), "probabilities": probs,
                "legend": {str(i): lv for i, lv in enumerate(q["criteria"])}, "confidence": probs[best]}, n_eval

    def decide(self, state, questions: dict) -> Decision:
        """Lazy: next_action first, then only what the gate and controller read for that choice
        (the chosen action's `<action>__*` questions; goal_reached only if the choice is `finish`).
        Skipped questions are listed in raw["skipped"] and get no answer."""
        self.calls += 1
        t0 = time.time()
        state_text = json.dumps(state, ensure_ascii=False, default=str)
        answers, evaluated = {}, 0
        try:
            if "next_action" in questions:
                answers["next_action"], n = self._answer(state_text, "next_action", questions["next_action"])
                evaluated += n
                choice = answers["next_action"]["choice"]
                needed = [k for k in questions if k.startswith(f"{choice}__")]
                if choice == "finish" and "goal_reached" in questions:
                    needed.append("goal_reached")
            else:
                needed = list(questions)
            for key in needed:
                answers[key], n = self._answer(state_text, key, questions[key])
                evaluated += n
        except httpx.HTTPError as exc:
            raise ProviderError(f"local server: {type(exc).__name__}: {exc}") from exc
        ms = int((time.time() - t0) * 1000)
        return Decision(answers=answers, usage={"input_tokens": evaluated, "output_tokens": 0, "cost_usd": 0.0},
                        model=self.model, request_id="", latency_ms=ms,
                        raw={"skipped": [k for k in questions if k not in answers]})

    def close(self) -> None:
        self._client.close()
