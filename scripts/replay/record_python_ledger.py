"""Record a decision ledger with Python Cascode's own tiers, for build step 3's replay check.

Python Cascode writes no per-decision ledger of the shape the Elixir loop does, so this runs its ExactCache and
NearestCase (cascode/core/tiers.py, the code kept at the tag archive/python-1) in a Cascade, on a seeded stream of
inputs, with a scripted System 2 teaching every input both tiers pass on (`learn(..., "s2")`, as the controller
does). Each line records which tier decided, its action and confidence. The Elixir test replays the same inputs
through Cascode.Tier.ExactCache and Cascode.Tier.NearestCase at the same settings and expects the same decisions.

    python3 scripts/replay/record_python_ledger.py test/fixtures/python_replay.jsonl
"""
from __future__ import annotations

import json
import random
import subprocess
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[2]))

from cascode.core import ExactCache, MemoryStore, NearestCase  # noqa: E402
from cascode.core.cascade import Cascade, NoTierAnswered  # noqa: E402

SETTINGS = {"exact_cache": {"sources": ["s2", "person"], "max_confidence": 0.85},
            "nearest_case": {"k": 3, "agree": 2, "min_similarity": 0.95, "sources": ["s2", "person"], "max_confidence": 0.85}}
ACTIONS = ["refund", "ship", "ask"]
QUESTIONS = {"action": {"type": "choice", "criteria": {a: "" for a in ACTIONS}}}


def stream(seed: int = 0, n: int = 300):
    rng = random.Random(seed)
    centres = [[rng.uniform(-1, 1) for _ in range(4)] for _ in ACTIONS]
    seen = []
    for i in range(n):
        if seen and rng.random() < 0.25:                       # an input seen before, word for word
            yield rng.choice(seen)
            continue
        c = rng.randrange(len(ACTIONS))
        spread = rng.choice([0.05, 0.15, 0.3])                  # some neighbours near the similarity bound, some far
        vec = [round(x + rng.gauss(0, spread), 6) for x in centres[c]]
        action = ACTIONS[c] if rng.random() > 0.1 else rng.choice(ACTIONS)    # a teacher that is sometimes off
        item = ({"goal": "route the request", "observation": {"text": f"request {i}", "vec": vec}},
                {"action": action, "confidence": rng.choice([0.6, 0.8, 0.9, 0.95, 1.0])})
        seen.append(item)
        yield item


def main(out: str) -> None:
    store = MemoryStore()
    cascade = Cascade([("exact_cache", ExactCache(**SETTINGS["exact_cache"])),
                       ("nearest_case", NearestCase(store, lambda s: s["observation"]["vec"], **SETTINGS["nearest_case"]))])
    commit = subprocess.run(["git", "log", "-1", "--format=%H", "--", "cascode/core"], capture_output=True, text=True,
                            cwd=Path(__file__).resolve().parents[2]).stdout.strip()
    lines = [{"settings": SETTINGS, "python_core_commit": commit, "seed": 0}]
    for i, (state, teacher) in enumerate(stream()):
        try:
            dec = cascade.decide(state, QUESTIONS)
            a = dec.answers["action"]
            lines.append({"step": i, "input": state, "tier": dec.tier, "action": a["choice"], "confidence": a.get("confidence")})
        except NoTierAnswered:
            answers = {"action": {"type": "choice", "choice": teacher["action"], "confidence": teacher["confidence"]}}
            cascade.learn(state, QUESTIONS, answers, "s2")
            lines.append({"step": i, "input": state, "tier": "system2", **teacher})
    Path(out).write_text("".join(json.dumps(l, sort_keys=True) + "\n" for l in lines))
    tiers = [l.get("tier") for l in lines[1:]]
    print({t: tiers.count(t) for t in set(tiers)})


if __name__ == "__main__":
    main(sys.argv[1])
