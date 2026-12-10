#!/usr/bin/env python3
"""Which decision model is enough for a skill? One skill, one held-out set, one served decision model per run (2026-12-09).

    CASCODE_GATEWAY_URL=http://127.0.0.1:8090 CASCODE_GATEWAY_KEY=... CASCODE_DECIDER_MODEL=local/<gguf> \
    .venv/bin/python scripts/model_sweep.py PET_DIR OUT --label pplx-decider-flash-v1.3 [--n 40]

Only decision models ("System One" models: typed questions in, calibrated probabilities out, one forward pass, no text; binding B1,
/v1/systemone) are swept. Chat LLMs are not tried here as System 1: they were tried and cannot compete (the user, 2026-12-09), and
the roles they do fill (System 2, the agent, a skill's writer) need a different test (accuracy of text answers, no probabilities).
A server holds one model, so each run adds one labelled entry to OUT/sweep.json; run it once per served model (a local GGUF, the
decider behind the gateway, a hosted one). The held-out set is PET's dev spans (a seeded sample, the same for every run); gold grades
the answers and reaches nothing else. Per model: answers, abstentions (the skill's gate refused), errors among the answers with a Wilson
95% upper bound, latency, failures. The pick is the quickest model whose error bound is within `--target`.
"""
from __future__ import annotations

import argparse
import json
import os
import random
import statistics
import sys
import tempfile
import time
from pathlib import Path

REPO = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(REPO))
sys.path.insert(0, str(REPO / "scripts"))


def run_model(label: str, items: list[dict], decider_url: str, work: Path, openrouter_id: str = "") -> dict:
    from cascode.envs import doclabel
    from cascode.serve import DecisionService
    if openrouter_id:        # a decision model on OpenRouter's /api/alpha/decisions (binding B1); OPENROUTER_API_KEY in the environment
        from cascode.core import openrouter_decider
        key = os.environ.get("OPENROUTER_API_KEY")
        if not key:
            sys.exit("OPENROUTER_API_KEY is not set")
        provider = openrouter_decider(key, openrouter_id, retries=8, timeout=90.0)
    else:
        from cascode.models import _make_s1
        provider, _ = _make_s1("systemone", decider_url)
    svc = DecisionService(REPO / "skills" / "doclabel", work, provider=provider, arm="s1_only", calibration=None, model_id=label)
    rows = []
    try:
        for i, it in enumerate(items):
            t = time.time()
            try:
                r = svc.decide({"episode_id": f"m{i}", "span": {k: it[k] for k in ("doc_id", "line_no", "line", "start", "end")}})
                got = (r.get("params") or {}).get("type")
                rows.append({"ms": (time.time() - t) * 1000, "status": r["status"], "answer": got, "right": got == doclabel.gold_type(it)})
            except Exception as exc:  # noqa: BLE001
                rows.append({"ms": (time.time() - t) * 1000, "status": "failed", "answer": None, "right": False,
                             "why": f"{type(exc).__name__}: {str(exc)[:120]}"})
    finally:
        svc.close()
    return summarise(label, rows)


def summarise(model: str, rows: list[dict]) -> dict:
    from cascode.calibration.fit import wilson_upper
    answered = [r for r in rows if r["status"] == "decided"]
    errors = sum(not r["right"] for r in answered)
    lat = sorted(r["ms"] for r in rows)
    return {"model": model, "n": len(rows), "answered": len(answered), "abstained": sum(r["status"] == "held" for r in rows),
            "failed": sum(r["status"] == "failed" for r in rows), "errors": errors,
            "error_rate": round(errors / len(answered), 4) if answered else None,
            "error_upper95": round(wilson_upper(errors, len(answered)), 4) if answered else 1.0,
            "latency_ms_median": round(statistics.median(lat)) if lat else None,
            "latency_ms_p95": round(lat[int(0.95 * (len(lat) - 1))]) if lat else None,
            "first_failure": next((r["why"] for r in rows if r.get("why")), None)}


def pick(results: list[dict], target: float, min_answered: int) -> dict | None:
    """The quickest model whose error bound is within TARGET on at least MIN_ANSWERED answers."""
    ok = [r for r in results if r["answered"] >= min_answered and r["error_upper95"] <= target]
    return min(ok, key=lambda r: r["latency_ms_median"]) if ok else None


def main(argv=None):
    ap = argparse.ArgumentParser()
    ap.add_argument("pet")
    ap.add_argument("out")
    ap.add_argument("--label", required=True, help="a name for the served decision model, for the table")
    ap.add_argument("--openrouter-id", default="", help="a decision model on OpenRouter, e.g. perplexity/pplx-decider-v1.3:free (free ones: 20 calls a minute)")
    ap.add_argument("--decider-url", default="http://127.0.0.1:8092", help="the decision server's base URL (ignored through a gateway)")
    ap.add_argument("--n", type=int, default=40)
    ap.add_argument("--seed", type=int, default=0)
    ap.add_argument("--target", type=float, default=0.15)
    ap.add_argument("--min-answered", type=int, default=25)
    a = ap.parse_args(argv)
    pet = Path(a.pet).resolve()
    os.environ["CASCODE_DOCLABEL_ONTOLOGY"] = str(pet / "doclabel" / "ontology.json")
    os.environ["CASCODE_DOCLABEL_GOLD"] = str(pet / "doclabel" / "gold.jsonl")
    import curve_pet
    items = curve_pet.candidates(pet, "dev", "ceiling")
    random.Random(a.seed).shuffle(items)
    items = items[:a.n]
    out = Path(a.out)
    out.mkdir(parents=True, exist_ok=True)
    held = out / "sweep.json"
    prior = json.loads(held.read_text()) if held.exists() else {"results": []}
    if prior.get("results") and (prior["n"], prior["seed"]) != (a.n, a.seed):
        sys.exit(f"{held} was made with n={prior['n']} seed={prior['seed']}: the same sample is the point; use another OUT")
    r = run_model(a.label, items, a.decider_url, Path(tempfile.mkdtemp(dir=out)), a.openrouter_id)
    results = [x for x in prior["results"] if x["model"] != a.label] + [r]
    chosen = pick(results, a.target, a.min_answered)
    held.write_text(json.dumps({"skill": "doclabel (PET dev spans)", "n": a.n, "seed": a.seed, "target": a.target,
                                "results": results, "pick": chosen["model"] if chosen else None}, indent=1))
    for x in results:
        print(f"{x['model']:40s} answered {x['answered']:>3}/{x['n']}  abstained {x['abstained']:>2}  failed {x['failed']:>2}  "
              f"error {x['error_rate']}  (upper {x['error_upper95']})  median {x['latency_ms_median']} ms")
    print(f"\nquickest within {a.target:.0%} error (95% bound, >= {a.min_answered} answers): {chosen['model'] if chosen else 'none'}")


if __name__ == "__main__":
    main()
