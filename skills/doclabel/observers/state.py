"""Document-labelling observer: raw span record -> Observation (contracts §1).

Pure function: standard library only, no I/O, no clock, no randomness. It shows the line, the span
and the ontology's types; a first tier's proposal, when the corpus carries one, is shown as a field.
"""


def observe(raw, goal, prev):
    span, line = raw.get("span") or "", raw.get("line") or ""
    text = f"Line: {line}\nSpan: {span}"
    if raw.get("previous_line"):
        text = f"Previous line: {raw['previous_line']}\n" + text
    fields = {"doc_id": raw.get("doc_id"), "span": span, "line": line}
    if raw.get("proposed"):
        fields["proposed"] = raw["proposed"]
    return {
        "text": text,
        "fields": fields,
        "candidates": {"types": dict(raw.get("types") or {})},
        "terminal": False,
        "artifacts": [],
        "realtime": False,
    }
