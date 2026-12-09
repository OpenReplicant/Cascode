"""Morphogen workload for the `doclabel-skill` cell: System 1 alone labels every candidate span of the corpus.

The run never sees gold. The corpus and ontology come from MORPHOGEN_INPUTS (the operator's read-only data; unset, the
bundled made-up sample), and the in-process evaluator gets an empty gold file, so its own outcomes mean nothing. The
scorer (doclabel_score.py, from the base) judges the answers this prints against gold it alone can read
(MORPHOGEN_PRIVATE).

Prints one JSON line per span: {"case", "group", "line", "start", "end", "decided", "type"}, then {"spans": n}, which
Morphogen keeps as what the run reports about itself (reported.spans; it decides nothing).
Settings, from the operator's env file: CASCODE_DECIDER_URL (default http://127.0.0.1:8092).
"""
from __future__ import annotations

import json
import os
import sys
import tempfile
from pathlib import Path


def main() -> int:
    inputs = os.environ.get("MORPHOGEN_INPUTS")
    if inputs:
        os.environ["CASCODE_DOCLABEL_CORPUS"] = str(Path(inputs) / "corpus.jsonl")
        os.environ["CASCODE_DOCLABEL_ONTOLOGY"] = str(Path(inputs) / "ontology.json")
    tmp = Path(tempfile.mkdtemp(prefix="doclabel-run-"))
    empty = tmp / "no-gold.jsonl"
    empty.write_text("")
    os.environ["CASCODE_DOCLABEL_GOLD"] = str(empty)          # the run never holds gold

    from cascode.envs.doclabel import corpus_items
    from cascode.experiment.runner import run_arm

    items = corpus_items()
    out = tmp / "run"
    run_arm("s1_only", list(range(len(items))), out, skill_dir="skills/doclabel", live=True, s1_wire="systemone",
            s1_model=os.environ.get("CASCODE_DECIDER_URL", "http://127.0.0.1:8092"), calibration="auto")
    for p in sorted((out / "traces").glob("*.json")):
        t = json.loads(p.read_text())
        it = items[t["episode"]["seed"]]
        done = [s for s in t["steps"] if s.get("verdict") == "run" and s.get("action") == "set_type"]
        typ = (done[-1].get("params") or {}).get("type") if done else None
        print(json.dumps({"case": f"{it['doc_id']}#{it['cand_id']}", "group": it["doc_id"], "line": it["line_no"],
                          "start": it["start"], "end": it["end"], "decided": typ is not None, "type": typ}))
    # Morphogen removes the run's last JSON line as what the run reports about itself (judge.py `_result`), even
    # when a plain line follows it, so the workload ends on a JSON line of its own: it becomes reported.spans and
    # decides nothing.
    print(json.dumps({"spans": len(items)}))
    return 0


if __name__ == "__main__":
    sys.exit(main())
