"""Ask only the questions the gate and controller read, for providers that answer each question
separately (llama.cpp's /v1/systemone answers questions independently, so this changes no answer):
next_action first, then the chosen action's `<action>__*` questions, and goal_reached only when
the choice is `finish`. Skipped keys are listed in raw["skipped"]."""
from __future__ import annotations

from systemone_harness.provider import Decision


class LazyQuestions:
    def __init__(self, inner):
        self.inner, self.model = inner, getattr(inner, "model", "")

    def decide(self, state, questions: dict) -> Decision:
        if "next_action" not in questions:
            return self.inner.decide(state, questions)
        first = self.inner.decide(state, {"next_action": questions["next_action"]})
        choice = first.answers["next_action"]["choice"]
        rest = {k: q for k, q in questions.items()
                if k.startswith(f"{choice}__") or (k == "goal_reached" and choice == "finish")}
        answers, usage, latency = dict(first.answers), dict(first.usage), first.latency_ms
        if rest:
            more = self.inner.decide(state, rest)
            answers.update(more.answers)
            latency += more.latency_ms
            for k, v in more.usage.items():
                if isinstance(v, (int, float)) and isinstance(usage.get(k), (int, float)):
                    usage[k] += v
        return Decision(answers=answers, usage=usage, model=first.model, request_id=first.request_id,
                        latency_ms=latency, raw={"skipped": [k for k in questions if k not in answers]})
