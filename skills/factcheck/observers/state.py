"""Fact-check observer: one extracted fact and the passage it came from -> Observation (contracts §1).

raw: {"passage": text, "subject": str, "relation": str, "object": str, "source"?: where the passage is from}.
The caller (graphboard's Cognee task) sends the sentences that name either end, not the whole document.

Pure function: standard library only, no I/O, no clock, no randomness.
"""

LIMIT = 2000      # characters of passage shown; the rest is cut, and the cut is said


def observe(raw, goal, prev):
    passage = str(raw.get("passage") or "")
    if len(passage) > LIMIT:
        passage = passage[:LIMIT] + " [cut]"
    subject, relation, obj = (str(raw.get(k) or "") for k in ("subject", "relation", "object"))
    text = f"Passage: {passage}\nFact: {subject} | {relation} | {obj}"
    return {
        "text": text,
        "fields": {"subject": subject, "relation": relation, "object": obj, "source": raw.get("source")},
        "candidates": {},
        "terminal": False,
        "artifacts": [],
        "realtime": False,
    }
