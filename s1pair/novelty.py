"""Novelty detector v0 (harness-spec §4), separate from model confidence.

Built from dev traces (decision states only: no labels, outcomes or rewards). Per decision state:

    signature  (sorted observation keys, sorted feasible next_action options)
    text       observation.summary, as char 3-gram set

Fires when (a) the signature never appeared in dev, or (b) the Jaccard similarity of the text's 3-gram
set to its nearest dev neighbour with the same signature is below tau, where tau is the 1st percentile
of leave-one-episode-out nearest-neighbour similarity within dev. (Leave-one-*state*-out, as first
built, puts each state next to its own episode's previous step, which differs by one field; tau came out
too high and val false alarms were 6.8% instead of about 1%.)

The spec names a MinHash estimate of that similarity; at order-desk scale (hundreds of dev states,
compared only within a signature) exact Jaccard is cheap, so it is used instead (recorded in the spec's
Changes).
"""
from __future__ import annotations

import json
from dataclasses import dataclass
from pathlib import Path

from systemone_harness.actions import NEXT_ACTION


def _grams(text: str, n: int = 3) -> frozenset[str]:
    t = " ".join(str(text).lower().split())
    return frozenset(t[i:i + n] for i in range(max(len(t) - n + 1, 1)))


def _jaccard(a: frozenset, b: frozenset) -> float:
    if not a and not b:
        return 1.0
    return len(a & b) / len(a | b)


def signature(state: dict, questions: dict) -> str:
    obs = state.get("observation") or {}
    keys = sorted(k for k in obs if k != "summary")
    feasible = sorted((questions.get(NEXT_ACTION) or {}).get("criteria") or {})
    return json.dumps([keys, feasible])


def _text(state: dict) -> str:
    obs = state.get("observation") or {}
    return str(obs.get("summary") or "")


@dataclass
class Verdict:
    fires: bool
    why: str
    similarity: float | None = None


class NoveltyDetector:
    def __init__(self, refs: dict[str, list[frozenset]], tau: float, n_states: int):
        self.refs, self.tau, self.n_states = refs, tau, n_states

    @classmethod
    def fit(cls, states: list[tuple], percentile: float = 1.0) -> "NoveltyDetector":
        """`states`: (decision state, questions[, episode id]) from dev traces. Without episode ids every
        state is its own episode."""
        refs: dict[str, list[frozenset]] = {}
        episodes: dict[str, list] = {}
        for n, item in enumerate(states):
            st, qs = item[0], item[1]
            sig = signature(st, qs)
            refs.setdefault(sig, []).append(_grams(_text(st)))
            episodes.setdefault(sig, []).append(item[2] if len(item) > 2 else n)
        sims = []
        for sig, group in refs.items():
            eps = episodes[sig]
            for i, g in enumerate(group):
                others = [_jaccard(g, h) for j, h in enumerate(group) if eps[j] != eps[i]]
                if others:
                    sims.append(max(others))
        sims.sort()
        tau = sims[min(int(len(sims) * percentile / 100.0), len(sims) - 1)] if sims else 0.0
        return cls(refs, tau, len(states))

    def check(self, state: dict, questions: dict) -> Verdict:
        sig = signature(state, questions)
        group = self.refs.get(sig)
        if not group:
            return Verdict(True, f"unseen structure {sig}")
        g = _grams(_text(state))
        best = max(_jaccard(g, h) for h in group)
        if best < self.tau:
            return Verdict(True, f"summary similarity {best:.3f} < tau {self.tau:.3f}", best)
        return Verdict(False, "", best)

    @staticmethod
    def states_from_traces(trace_dir: str | Path, actor: str = "s1") -> list[tuple[dict, dict, str]]:
        """(state, questions, run_id) for every `actor` step."""
        out = []
        for p in sorted(Path(trace_dir).glob("*.json")):
            t = json.loads(p.read_text())
            for s in t["steps"]:
                if s.get("actor", "s1") == actor and s.get("questions"):
                    out.append((s["state"], s["questions"], t.get("run_id") or p.stem))
        return out
