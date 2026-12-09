"""Document labelling: give each proposed span a type from an ontology (third environment, 2026-12-06).

Generic: it reads three neutral files and knows nothing about who wrote them (format in
s1-specs/doclabel-format.md). One episode is one candidate span, so a refusal holds that span for a
person (or System 2) without ending the rest of the document; per-document figures are summed over
episodes by `doc_id`.

    corpus    JSONL, one document per line:
              {"doc_id", "lines": [str], "candidates": [{"id", "line", "start", "end",
                                                         "text"?, "proposed"?: {"type", "score", "by"}}]}
    ontology  JSON {"types": {name: description}}
    gold      JSONL, evaluator only: {"doc_id", "line", "start", "end", "type"}

Seed = the candidate's index in file order (documents in order, candidates in order). Paths come from
CASCODE_DOCLABEL_CORPUS, CASCODE_DOCLABEL_ONTOLOGY and CASCODE_DOCLABEL_GOLD; unset, the bundled made-up
sample (`doclabel_sample/`) is used.

Hidden (evaluator only): the gold type, `goal_met()`, `reward_total()`. The decision path holds a `PublicView`.
"""
from __future__ import annotations

import copy
import hashlib
import json
import os
from functools import lru_cache
from pathlib import Path

from ..core import Environment, Observation, Result

ENV_ID = "doclabel"
SAMPLE = Path(__file__).with_name("doclabel_sample")
NONE = "not_an_entity"
NONE_DESCRIPTION = "none of the types above: the span is not something the ontology names (a date, a place, a description)"
GOAL = "Give the marked span its type from the ontology, or say that it is none of them."


def paths() -> dict[str, Path]:
    return {"corpus": Path(os.environ.get("CASCODE_DOCLABEL_CORPUS") or SAMPLE / "corpus.jsonl"),
            "ontology": Path(os.environ.get("CASCODE_DOCLABEL_ONTOLOGY") or SAMPLE / "ontology.json"),
            "gold": Path(os.environ.get("CASCODE_DOCLABEL_GOLD") or SAMPLE / "gold.jsonl")}


class FormatError(ValueError):
    pass


def _key(p: Path) -> tuple[str, float]:
    return str(p.resolve()), p.stat().st_mtime


@lru_cache(maxsize=8)
def _items(path: str, _mtime: float) -> tuple[dict, ...]:
    out = []
    for n, raw in enumerate(Path(path).read_text().splitlines(), 1):
        if not raw.strip():
            continue
        try:
            doc = json.loads(raw)
            doc_id, lines = str(doc["doc_id"]), list(doc["lines"])
            cands = doc["candidates"]
        except (KeyError, TypeError, ValueError) as exc:
            raise FormatError(f"corpus line {n}: {exc!r}") from exc
        for c in cands:
            try:
                ln, s, e = int(c["line"]), int(c["start"]), int(c["end"])
                text = lines[ln]
            except (KeyError, TypeError, ValueError, IndexError) as exc:
                raise FormatError(f"corpus line {n}, candidate {c.get('id')!r}: {exc!r}") from exc
            if not 0 <= s < e <= len(text):
                raise FormatError(f"corpus line {n}, candidate {c.get('id')!r}: offsets {s}-{e} outside the line")
            span = text[s:e]
            if c.get("text") is not None and c["text"] != span:
                raise FormatError(f"corpus line {n}, candidate {c.get('id')!r}: text {c['text']!r} != line[{s}:{e}] {span!r}")
            out.append({"doc_id": doc_id, "cand_id": str(c.get("id") or f"{ln}:{s}-{e}"), "line_no": ln,
                        "start": s, "end": e, "span": span, "line": text,
                        "previous_line": lines[ln - 1] if ln > 0 else "", "proposed": c.get("proposed")})
    return tuple(out)


def corpus_items() -> tuple[dict, ...]:
    return _items(*_key(paths()["corpus"]))


@lru_cache(maxsize=8)
def _ontology(path: str, _mtime: float) -> dict[str, str]:
    d = json.loads(Path(path).read_text())
    types = d.get("types") if isinstance(d, dict) else None
    if not isinstance(types, dict) or not types or NONE in types:
        raise FormatError(f"ontology: need {{'types': {{name: description}}}} with at least one type, not {NONE!r}")
    return {str(k): str(v) for k, v in types.items()}


def ontology() -> dict[str, str]:
    return dict(_ontology(*_key(paths()["ontology"])))


@lru_cache(maxsize=8)
def _gold(path: str, _mtime: float) -> dict[tuple[str, int], tuple[tuple[int, int, str], ...]]:
    by: dict[tuple[str, int], list] = {}
    for n, raw in enumerate(Path(path).read_text().splitlines(), 1):
        if not raw.strip():
            continue
        try:
            g = json.loads(raw)
            by.setdefault((str(g["doc_id"]), int(g["line"])), []).append((int(g["start"]), int(g["end"]), str(g["type"])))
        except (KeyError, TypeError, ValueError) as exc:
            raise FormatError(f"gold line {n}: {exc!r}") from exc
    return {k: tuple(v) for k, v in by.items()}


def gold_type(item: dict) -> str:
    """The gold answer for a candidate: the type of the gold span it matches, or NONE.

    Match: same document and line; an exact span first, else a gold span that contains the candidate or
    lies inside it (the larger overlap wins, then the first listed)."""
    spans = _gold(*_key(paths()["gold"])).get((item["doc_id"], item["line_no"]), ())
    s, e = item["start"], item["end"]
    for gs, ge, t in spans:
        if (gs, ge) == (s, e):
            return t
    best, size = NONE, 0
    for gs, ge, t in spans:
        if (gs <= s and e <= ge) or (s <= gs and ge <= e):
            ov = min(e, ge) - max(s, gs)
            if ov > size:
                best, size = t, ov
    return best


def data_sha256() -> dict[str, str]:
    """Hashes of the three files, for the run's record (which corpus, which gold)."""
    return {k: hashlib.sha256(p.read_bytes()).hexdigest() for k, p in paths().items()}


def options_of(types: dict[str, str]) -> dict[str, str]:
    """The choices a span is offered: the ontology's types and not_an_entity."""
    return {**types, NONE: NONE_DESCRIPTION}


def span_raw(it: dict, options: dict[str, str]) -> dict:
    """What the skill's observer reads for one span. Shared by the environment and the decision service, so both
    show System 1 the same thing (no gold either way)."""
    return {"doc_id": it["doc_id"], "line_no": it["line_no"], "line": it["line"],
            "previous_line": it.get("previous_line", ""), "span": it["span"], "start": it["start"], "end": it["end"],
            "proposed": copy.deepcopy(it.get("proposed")), "types": dict(options)}


def span_observation(it: dict, options: dict[str, str], terminal: bool = False) -> Observation:
    text = f"Line: {it['line']}\nSpan: {it['span']}"
    return Observation(text=text, fields={"doc_id": it["doc_id"], "span": it["span"], "line": it["line"]},
                       candidates={"types": dict(options)}, terminal=terminal)


def request_item(req: dict) -> dict:
    """A span from a service request: {doc_id, line_no, line, start, end, previous_line?, proposed?}. The span is cut
    from the line, so a request cannot claim a span the line does not hold."""
    try:
        line, s, e = str(req["line"]), int(req["start"]), int(req["end"])
        doc_id, ln = str(req["doc_id"]), int(req.get("line_no", 0))
    except (KeyError, TypeError, ValueError) as exc:
        raise FormatError(f"span request: {exc!r}") from exc
    if not 0 <= s < e <= len(line):
        raise FormatError(f"span request: offsets {s}-{e} outside the line")
    if req.get("span") is not None and req["span"] != line[s:e]:
        raise FormatError(f"span request: span {req['span']!r} != line[{s}:{e}] {line[s:e]!r}")
    return {"doc_id": doc_id, "line_no": ln, "line": line, "previous_line": str(req.get("previous_line") or ""),
            "span": line[s:e], "start": s, "end": e, "proposed": req.get("proposed")}


class DocLabelEnv(Environment):
    """`DocLabelEnv(seed)`: one candidate span. One action, `set_type(type)`; `type` is an ontology type or
    `not_an_entity`, offered beside the types so the whole decision is one question (2026-12-06: asked as a
    separate action first, without the types in view, the model chose not_an_entity for most spans)."""

    def __init__(self, seed: int):
        items = corpus_items()
        if not 0 <= int(seed) < len(items):
            raise IndexError(f"seed {seed}: the corpus has {len(items)} candidates (0-{len(items) - 1})")
        self.seed = int(seed)
        self.item = items[self.seed]
        self.types = ontology()
        self.options = options_of(self.types)
        self.goal = GOAL
        self.reset()

    def reset(self, goal: str | None = None) -> None:
        self._answer: str | None = None

    @property
    def terminal(self) -> bool:
        return self._answer is not None

    def raw(self) -> dict:
        return span_raw(self.item, self.options)

    def observe(self) -> Observation:
        return span_observation(self.item, self.options, terminal=self.terminal)

    def execute(self, action: str, params: dict) -> Result:
        if self.terminal:
            return Result(ok=False, text="This span is already decided.", terminal=True)
        if action == "set_type":
            t = (params or {}).get("type")
            if t not in self.options:
                return Result(ok=False, text=f"{t!r} is not a type in the ontology.")
            self._answer = t
        else:
            return Result(ok=False, text=f"{action!r} is not an action.")
        return Result(ok=True, text=f"Recorded: {self._answer}.", fields={"answer": self._answer}, terminal=True)

    # ------------------------------------------------------------ hidden (evaluator only)
    def gold(self) -> str:
        return gold_type(self.item)

    def goal_met(self) -> bool:
        return self._answer is not None and self._answer == self.gold()

    def reward_total(self) -> float:
        return 1.0 if self.goal_met() else 0.0


class PublicView(Environment):
    """What the decision path holds: observe/execute/reset/raw. No gold, no goal check."""

    def __init__(self, env: DocLabelEnv):
        self._observe, self._execute, self._reset, self._raw = env.observe, env.execute, env.reset, env.raw
        self.goal = env.goal
        self.env_id = ENV_ID

    def reset(self, goal: str) -> None:
        self._reset(goal)

    def observe(self) -> Observation:
        return self._observe()

    def execute(self, action: str, params: dict) -> Result:
        return self._execute(action, params)

    def raw(self) -> dict:
        return copy.deepcopy(self._raw())


def oracle_answer(seed: int) -> tuple[str, dict]:
    t = DocLabelEnv(seed).gold()
    return ("set_type", {"type": t})


def group_of(seed: int) -> str:
    """Reporting group: the gold type (evaluator-side, never in a decision state)."""
    return DocLabelEnv(seed).gold()


def request_parts(span: dict, cache: dict):
    """The decision service's "span" request (cascode/serve.py REQUEST_ADAPTERS): (Observation, raw, goal, env_id).
    Raises ValueError (FormatError) on a malformed span."""
    if "options" not in cache:
        cache["options"] = options_of(ontology())
    item = request_item(span)
    return span_observation(item, cache["options"]), span_raw(item, cache["options"]), GOAL, ENV_ID
