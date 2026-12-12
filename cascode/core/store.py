"""Store: what the cascade's tiers accumulate and query (boundary doc, "Where each new piece lands in graphboard").

Eight operations, the ones graphboard's engine serves at `POST /engine/<graph>/v1/<op>` (graphboard `enginewire.py`):
`put`/`get` a node, `link`, `count` (atomic add on an edge's named number), `neighbours`, `ancestors` (a situation's
parents, nearest first), `vector` and `nearest`. `MemoryStore` is the default and the reference for what each means;
`WireStore` speaks to graphboard over HTTP (files and wires only, no import). Nothing here takes a label or a reward.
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


class StoreError(RuntimeError):
    pass


class WireStore:
    """graphboard's engine over HTTP. `client` is an httpx.Client (tests pass one with a mock transport)."""

    def __init__(self, base_url: str, graph: str, client=None, timeout: float = 5.0):
        import httpx
        self.base = f"{base_url.rstrip('/')}/engine/{graph}/v1/"
        self._client = client or httpx.Client(timeout=timeout)

    def _call(self, op: str, body: dict):
        import httpx
        try:
            r = self._client.post(self.base + op, json=body)
        except httpx.HTTPError as exc:
            raise StoreError(f"{op}: {type(exc).__name__}: {exc}") from exc
        if r.status_code != 200:
            raise StoreError(f"{op}: HTTP {r.status_code}: {r.text[:200]}")
        return r.json()["ok"]

    def put(self, id, data):
        self._call("node", {"id": id, "data": data})

    def get(self, id):
        return self._call("get", {"id": id})

    def link(self, source, relation, target, fields=None):
        self._call("edge", {"source": source, "relation": relation, "target": target, "fields": fields or {}})

    def count(self, source, relation, target, name, by=1):
        return self._call("count", {"source": source, "relation": relation, "target": target, "name": name, "by": by})

    def neighbours(self, id, relation=None, back=False):
        return self._call("neighbours", {"id": id, "relation": relation, "back": back})

    def ancestors(self, id, relation, limit=32):
        return [tuple(x) for x in self._call("ancestors", {"id": id, "relation": relation, "limit": limit})]

    def vector(self, id, model, vector):
        self._call("vector", {"id": id, "model": model, "vector": list(vector)})

    def nearest(self, model, vector, k=5):
        return [tuple(x) for x in self._call("nearest", {"model": model, "vector": list(vector), "k": k})]

    def close(self):
        self._client.close()
