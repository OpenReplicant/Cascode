"""Store: what the cascade's tiers accumulate and query (boundary doc, "Where each new piece lands in graphboard").

Eight operations: `put`/`get` a node, `link`, `count` (atomic add on an edge's named number), `neighbours`, `ancestors`
(a situation's parents, nearest first), `vector` and `nearest`. `MemoryStore` is the store and the reference for what
each means. Nothing here takes a label or a reward. (`WireStore`, a client of graphboard's `/engine/` route, went with
that route on 2026-12-12: Cognee is the memory engine, Substrate S-246 and S-247, and a cascade's cases, which hold
answers, are kept out of memory the agent's hooks recall.)
"""
from __future__ import annotations

import math


class MemoryStore:
    """`max_vectors` bounds each vector model (a kNN's cases): past it the oldest vector goes, with the node of the same
    id (a case lives as one node and one vector), and a re-taught id counts as new. None (the default) keeps everything,
    and `nearest` scans every vector of the model."""

    def __init__(self, max_vectors: int | None = None):
        if max_vectors is not None and max_vectors < 1:
            raise ValueError("max_vectors must be at least 1 (or None: no bound)")
        self.nodes, self.edges, self.vectors = {}, {}, {}
        self.max_vectors = max_vectors

    def put(self, id: str, data: dict) -> None:
        self.nodes[id] = {**self.nodes.get(id, {}), **data}

    def get(self, id: str) -> dict | None:
        return self.nodes.get(id)

    def link(self, source: str, relation: str, target: str, fields: dict | None = None) -> None:
        self.edges[(source, relation, target)] = {**self.edges.get((source, relation, target), {}), **(fields or {})}

    def count(self, source: str, relation: str, target: str, name: str, by: float = 1):
        held = self.edges.setdefault((source, relation, target), {})
        held[name] = held.get(name, 0) + by
        return held[name]

    def neighbours(self, id: str, relation: str | None = None, back: bool = False) -> list[dict]:
        end = 2 if back else 0
        return [{"source": s, "relation": r, "target": t, "fields": f} for (s, r, t), f in sorted(self.edges.items())
                if (s, r, t)[end] == id and relation in (None, r)]

    def ancestors(self, id: str, relation: str, limit: int = 32) -> list[tuple[str, int]]:
        seen, found, level = {id}, [], [id]
        for depth in range(1, limit + 1):
            level = sorted({e["target"] for i in level for e in self.neighbours(i, relation)} - seen)
            if not level:
                break
            seen.update(level)
            found += [(i, depth) for i in level]
        return found

    def vector(self, id: str, model: str, vector: list[float]) -> None:
        held = self.vectors.setdefault(model, {})
        held.pop(id, None)                       # a re-taught id is the newest
        held[id] = [float(x) for x in vector]
        while self.max_vectors is not None and len(held) > self.max_vectors:
            old = next(iter(held))               # dicts keep insertion order: the oldest first
            del held[old]
            if not any(old in other for other in self.vectors.values()):
                self.nodes.pop(old, None)

    def nearest(self, model: str, vector: list[float], k: int = 5) -> list[tuple[str, float]]:
        def cos(a, b):
            size = math.hypot(*a) * math.hypot(*b)
            return sum(x * y for x, y in zip(a, b, strict=True)) / size if size else 0.0
        return sorted(((i, cos(vector, v)) for i, v in self.vectors.get(model, {}).items()), key=lambda x: (-x[1], x[0]))[:k]
