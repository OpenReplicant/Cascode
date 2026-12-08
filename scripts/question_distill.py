"""Distillation by question, first test (plan §2c, the user 2026-12-07): which questions did System 2 answer before
each write, and what kind of component could answer each?

For every database write in the given runs' traces (τ² retail, train tasks only), System 2 (NIM) is shown the store
policy, the conversation up to the write, and the write itself, and lists the questions that had to be answered to
make it, each tagged with a kind:

  observe   "what am I looking at": needs an observer (a view, a field)
  act       "how can I affect X": needs an action or controller that does not exist
  rule      a check decidable from the transcript by a fixed rule (status is pending; identity verified)
  lookup    copying a value already in the transcript (an id, a payment method)
  judgment  needs understanding the customer's words or weighing options (which item they mean)

This analyses decisions; it grades nothing (no reward, no labels in the prompt). Usage:

  python scripts/question_distill.py --runs runs/t2-s2nim-train6-v3 runs/t2-pair-train74 --out runs/question-distill-tau2
Needs NVIDIA_API_KEY in the environment (`--env-file .env` style: export it first).
"""
from __future__ import annotations

import argparse
import collections
import glob
import json
import os
import time
from pathlib import Path

import httpx

URL = "https://integrate.api.nvidia.com/v1/chat/completions"
MODEL = "nvidia/nemotron-3.5-super-vl-120b-a12b"
WRITES = {"exchange_delivered_order_items", "return_delivered_order_items", "cancel_pending_order",
          "modify_pending_order_items", "modify_pending_order_address", "modify_pending_order_payment",
          "modify_user_address"}
KINDS = ("observe", "act", "rule", "lookup", "judgment")

PROMPT = """You are analysing a customer-service agent's decision. Below are the store policy, the conversation up to
a database write, and the write itself.

List every question the agent had to answer (explicitly or implicitly) to decide that this exact write, with these
exact arguments, was right at this point. Include the policy checks, the choice of each argument, and whether to act
now. Tag each question with one kind:
  observe  - "what am I looking at": understanding the state needs a better view of it
  act      - "how can I affect X": the agent needed an action that does not exist
  rule     - a check a fixed rule over the transcript could decide (e.g. order status is "delivered")
  lookup   - copying a value that is already in the transcript (an id, a payment method id)
  judgment - needs understanding the customer's words or weighing options

Reply with JSON only: {"questions": [{"q": "...", "kind": "...", "answer": "...", "evidence": "<= 15 words"}]}

STORE POLICY:
{policy}

CONVERSATION UP TO THE WRITE:
{transcript}

THE WRITE:
{call}"""


def writes(run_dirs: list[str]):
    for d in run_dirs:
        for f in sorted(glob.glob(f"{d}/traces/*.json")):
            t = json.loads(Path(f).read_text())
            if (t.get("episode") or {}).get("seed", 0) < 1000:
                continue                                   # train tasks only; the test split stays unopened
            for i, s in enumerate(t["steps"]):
                if s["action"] in WRITES and s["verdict"] == "run":
                    yield t["run_id"], i, s["action"], s.get("params") or {}, s["state"]["observation"]["summary"]


def ask(client: httpx.Client, prompt: str) -> tuple[dict, dict]:
    for attempt in range(10):
        r = client.post(URL, json={"model": MODEL, "messages": [{"role": "user", "content": prompt}],
                                   "temperature": 0.0, "max_tokens": 16000})
        if r.status_code in (429, 500, 502, 503):
            time.sleep(min(15 * (attempt + 1), 60))      # NIM: 40/min; wait out the window
            continue
        r.raise_for_status()
        body = r.json()
        choice = body["choices"][0]
        text = choice["message"].get("content") or ""
        start = text.find("{")
        if start < 0:
            raise RuntimeError(f"no JSON in the reply (finish_reason {choice.get('finish_reason')}, "
                               f"{len(text)} characters, usage {body.get('usage', {}).get('completion_tokens')})")
        obj, _ = json.JSONDecoder(strict=False).raw_decode(text[start:])
        return obj, body.get("usage") or {}
    raise RuntimeError("NIM kept failing")


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--runs", nargs="+", required=True)
    ap.add_argument("--out", required=True)
    ap.add_argument("--provider", choices=["nim", "openrouter"], default="nim",
                    help="openrouter: the same Nemotron VL model, NVIDIA-served, with its own rate limits")
    ap.add_argument("--policy", default="../tau2-bench/data/tau2/domains/retail/policy.md")
    a = ap.parse_args()
    out = Path(a.out)
    out.mkdir(parents=True, exist_ok=True)
    policy = Path(a.policy).read_text()
    global URL, MODEL
    if a.provider == "openrouter":
        URL, MODEL = "https://openrouter.ai/api/v1/chat/completions", "nvidia/nemotron-3.5-super-vl:free"
        key = os.environ["OPENROUTER_API_KEY"]
    else:
        key = os.environ["NVIDIA_API_KEY"]
    client = httpx.Client(headers={"Authorization": f"Bearer {key}"}, timeout=180)
    rows, kinds, by_action = [], collections.Counter(), collections.defaultdict(collections.Counter)
    seen = set()
    done = {(r["run_id"], r["step"]) for r in map(json.loads, (out / "questions.jsonl").read_text().splitlines())} \
        if (out / "questions.jsonl").exists() else set()
    live = (out / "questions.jsonl").open("a")          # one line per write as it is analysed, so a stop loses nothing
    for run_id, i, action, params, transcript in writes(a.runs):
        if (run_id, i) in done:
            continue
        key = (run_id, i)
        if key in seen:
            continue
        seen.add(key)
        call = f"{action}({json.dumps(params)})"
        try:
            obj, usage = ask(client, PROMPT.replace("{policy}", policy).replace("{transcript}", transcript)
                             .replace("{call}", call))
        except Exception as exc:  # noqa: BLE001
            print(f"{run_id} step {i}: {exc}")
            continue
        qs = [q for q in obj.get("questions") or [] if q.get("kind") in KINDS]
        for q in qs:
            kinds[q["kind"]] += 1
            by_action[action][q["kind"]] += 1
        row = {"run_id": run_id, "step": i, "action": action, "questions": qs, "usage": usage}
        live.write(json.dumps(row) + "\n")
        live.flush()
        print(f"{run_id} step {i} {action}: {len(qs)} questions {dict(collections.Counter(q['kind'] for q in qs))}",
              flush=True)
    live.close()
    rows = [json.loads(x) for x in (out / "questions.jsonl").read_text().splitlines()]
    kinds, by_action = collections.Counter(), collections.defaultdict(collections.Counter)
    for r in rows:
        for q in r["questions"]:
            kinds[q["kind"]] += 1
            by_action[r["action"]][q["kind"]] += 1
    total = sum(kinds.values())
    summary = {"writes": len(rows), "questions": total, "per_write": round(total / max(len(rows), 1), 1),
               "by_kind": {k: kinds[k] for k in KINDS},
               "share": {k: round(kinds[k] / max(total, 1), 3) for k in KINDS},
               "by_action": {k: dict(v) for k, v in by_action.items()}, "model": MODEL, "runs": a.runs}
    (out / "summary.json").write_text(json.dumps(summary, indent=1))
    print(json.dumps(summary, indent=1))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
