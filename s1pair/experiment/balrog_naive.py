"""BALROG's naive agent on BabyAI, reproduced outside our harness: a baseline for any System 2.

Same as BALROG (github.com/balrog-ai/BALROG, balrog/agents/naive.py, prompt_builder/history.py,
environments/babyai_text, evaluator.py), checked against the clone in tests/test_balrog_naive.py:
- the instruction prompt (BALROG's text, with the mission) as the first user message;
- observations are the description lines with "You see " removed, one per line;
- history: alternating "Observation:" user turns and the action as an assistant turn, the last 16
  observations kept; the newest is "Current Observation:", followed by the naive instruction;
- the reply: letters, whitespace and ':' kept, stripped; anything not exactly one of the six actions
  becomes "go forward", and the next observation says so (feedback_on_invalid_action);
- the episode runs to success or the environment's step budget; no early stop.
Success = reward > 0 (BALROG's BabyAI progression).

Differences, all from running on the user's Claude plan through the Agent SDK: the messages are sent
as one role-labelled transcript in a single prompt (the SDK takes one prompt per call), with an
empty system prompt (BALROG sends none), and sampling settings are Claude Code's, not BALROG's
temperature 1.0 / max_tokens 8192. Seeds are ours (test split 0-49, 10 per sub-task), not BALROG's.
"""
from __future__ import annotations

import json
import re
import time
from collections import deque
from dataclasses import dataclass, field

from .provenance import provenance

ACTIONS = {
    "turn left": "turn to the left",
    "turn right": "turn to the right",
    "go forward": "take one step forward",
    "pick up": "pick up the object below you",
    "drop": "drop the object that you are holding",
    "toggle": "manipulate the object in front of you",
}
DEFAULT_ACTION = "go forward"
NAIVE_INSTRUCTION = ("You always have to output one of the above actions at a time and no other text. "
                     "You always have to output an action until the episode terminates.")
MAX_TEXT_HISTORY = 16


def instruction_prompt(mission: str) -> str:
    action_strings = ",\n".join(f"{action}: {description}" for action, description in ACTIONS.items())
    return f"""
You are an agent playing a simple navigation game. Your goal is to {mission}. The following are the possible actions you can take in the game, followed by a short description of each action:

{action_strings}.

In a moment I will present you an observation.

Tips:
- Once the desired object you want to interact or pickup in front of you, you can use the 'toggle' action to interact with it.
- It doesn't make sense to repeat the same action over and over if the observation doesn't change.

PLAY!
""".strip()


def observation_text(descriptions: list[str]) -> str:
    return "\n".join(d.replace("You see ", "") for d in descriptions)


def filter_letters(text: str) -> str:
    return re.sub(r"[^a-zA-Z\s:]", "", text)


class History:
    """BALROG's HistoryPromptBuilder, text only, no reasoning."""

    def __init__(self, system_prompt: str, max_text_history: int = MAX_TEXT_HISTORY):
        self.system_prompt = system_prompt
        self.max_text_history = max_text_history
        self.events: deque = deque(maxlen=max_text_history * 2)

    def observe(self, text: str) -> None:
        self.events.append({"type": "observation", "text": text})

    def act(self, action: str) -> None:
        self.events.append({"type": "action", "action": action})

    def messages(self) -> list[tuple[str, str]]:
        out = [("user", self.system_prompt)] if self.system_prompt else []
        keep, needed = set(), self.max_text_history
        for i in reversed(range(len(self.events))):
            if self.events[i]["type"] == "observation" and needed > 0:
                keep.add(i)
                needed -= 1
        for i, e in enumerate(self.events):
            if e["type"] == "observation":
                parts = ["Current Observation:" if i == len(self.events) - 1 else "Observation:"]
                if i in keep:
                    parts.append(e["text"])
                out.append(("user", "\n".join(parts)))
            else:
                out.append(("assistant", e["action"]))
        if out and out[-1][0] == "user":
            out[-1] = ("user", out[-1][1] + "\n\n" + NAIVE_INSTRUCTION)
        return out


def transcript(messages: list[tuple[str, str]]) -> str:
    """The messages as one prompt, for a client that takes a single prompt per call."""
    return "\n\n".join(f"[{role}]\n{content}" for role, content in messages)


@dataclass
class Episode:
    seed: int
    subtask: str
    mission: str
    success: bool = False
    reward: float = 0.0
    steps: int = 0
    invalid: int = 0
    actions: list = field(default_factory=list)
    replies: list = field(default_factory=list)
    latency_ms: list = field(default_factory=list)
    input_tokens: int = 0
    output_tokens: int = 0
    cost_usd: float = 0.0
    error: str | None = None
    models: list = field(default_factory=list)


def run_episode(seed: int, generate) -> Episode:
    """`generate(prompt) -> (text, usage, latency_ms)`. Plays one BabyAI episode the way BALROG does."""
    from ..envs.babyai import ACTIONS as ENV_ACTIONS, BabyAIEnv
    by_balrog_name = {balrog: name for name, (balrog, _) in ENV_ACTIONS.items()}
    env = BabyAIEnv(seed)
    ep = Episode(seed=seed, subtask=env.subtask, mission=env.goal)
    hist = History(instruction_prompt(env.goal))
    text = observation_text(env.raw()["descriptions"])
    action = None
    for _ in range(env.raw()["max_steps"]):
        if action is not None:
            hist.act(action)
        hist.observe(text)
        try:
            reply, usage, ms = generate(transcript(hist.messages()))
        except Exception as exc:  # noqa: BLE001 - a client failure ends the episode, recorded
            ep.error = f"{type(exc).__name__}: {exc}"
            break
        ep.latency_ms.append(ms)
        ep.input_tokens += int(usage.get("input_tokens") or 0)
        ep.output_tokens += int(usage.get("output_tokens") or 0)
        ep.cost_usd += float(usage.get("cost_usd") or 0.0)
        if usage.get("model") and usage["model"] not in ep.models:
            ep.models.append(usage["model"])
        completion = filter_letters(reply.strip())
        action = completion if completion in ACTIONS else DEFAULT_ACTION
        ep.replies.append(reply[:200])
        ep.actions.append(action)
        ep.invalid += action != completion
        env.execute(by_balrog_name[action], {})
        ep.steps += 1
        text = observation_text(env.raw()["descriptions"])
        if action != completion:
            text = (f"\n\nYour previous output did not contain a valid action. Defaulted to action: {action}"
                    f"\n\nObservation:\n" + text)
        if env.terminal:
            break
    ep.success, ep.reward = env.goal_met(), round(env.reward_total(), 6)
    return ep


def claude_code_generate(model: str = "haiku", timeout_s: float = 300.0):
    """A `generate` on the user's Claude plan (Agent SDK): no tools, one turn, empty system prompt, none of the
    user's context (`bare_options`)."""
    import asyncio

    from claude_agent_sdk import query

    from ..s2.claude_code import bare_options
    opts = bare_options("", model)       # BALROG sends no system prompt; "" is what the SDK sends for None

    async def ask(prompt):
        text, usage, served = "", {}, model
        async for msg in query(prompt=prompt, options=opts):
            kind = type(msg).__name__
            if kind == "AssistantMessage":
                served = getattr(msg, "model", None) or served
                text += "".join(b.text for b in getattr(msg, "content", []) or [] if type(b).__name__ == "TextBlock")
            elif kind == "ResultMessage":
                if getattr(msg, "is_error", False):
                    raise RuntimeError(f"claude session error: {getattr(msg, 'result', '')}")
                u = getattr(msg, "usage", None) or {}
                usage = {"input_tokens": int(u.get("input_tokens") or 0) + int(u.get("cache_read_input_tokens") or 0)
                         + int(u.get("cache_creation_input_tokens") or 0),
                         "output_tokens": int(u.get("output_tokens") or 0),
                         "cost_usd": getattr(msg, "total_cost_usd", None), "model": served}
                text = text or (getattr(msg, "result", None) or "")
        return text, usage

    def generate(prompt):
        t0 = time.time()
        text, usage = asyncio.run(asyncio.wait_for(ask(prompt), timeout_s))
        return text, usage, int((time.time() - t0) * 1000)

    return generate


def run(seeds: list[int], out, generate, workers: int = 1) -> dict:
    from concurrent.futures import ThreadPoolExecutor
    from pathlib import Path
    out = Path(out)
    out.mkdir(parents=True, exist_ok=True)
    import threading
    lock, eps = threading.Lock(), []
    with (out / "episodes.jsonl").open("w") as f:
        def one(seed):                  # each episode is written as it finishes, so a stopped run keeps them
            e = run_episode(seed, generate)
            with lock:
                eps.append(e)
                f.write(json.dumps(e.__dict__) + "\n")
                f.flush()
        with ThreadPoolExecutor(max_workers=max(workers, 1)) as pool:
            list(pool.map(one, seeds))
    eps.sort(key=lambda e: seeds.index(e.seed))
    n = len(eps)
    p = sum(e.success for e in eps) / n if n else 0.0
    by: dict = {}
    for e in eps:
        by.setdefault(e.subtask, []).append(e.success)
    lat = sorted(x for e in eps for x in e.latency_ms)
    summary = {"agent": "balrog-naive (faithful)", "episodes": n, "success": sum(e.success for e in eps),
               "progress_pct": round(100 * p, 2), "standard_error_pct": round(100 * (p * (1 - p) / n) ** 0.5, 2) if n else None,
               "by_subtask": {k: f"{sum(v)}/{len(v)}" for k, v in sorted(by.items())},
               "mean_reward": round(sum(e.reward for e in eps) / n, 4) if n else 0,
               "steps_per_episode": round(sum(e.steps for e in eps) / n, 2) if n else 0,
               "invalid_replies": sum(e.invalid for e in eps), "errors": sum(e.error is not None for e in eps),
               "latency_ms_median": lat[len(lat) // 2] if lat else None,
               "tokens": sum(e.input_tokens + e.output_tokens for e in eps),
               "cost_usd_notional": round(sum(e.cost_usd for e in eps), 4),
               "provenance": provenance(seeds)}
    (out / "summary.json").write_text(json.dumps(summary, indent=1))
    return summary
