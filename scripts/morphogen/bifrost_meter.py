#!/usr/bin/env python3
"""Morphogen's meter for a bifrost gateway (draft, 2026-12-06). It is the operator's tool and runs outside the run.

    bifrost_meter.py open RUN_ID    -> {"env": {"CASCODE_GATEWAY_KEY": "<a fresh virtual key for this run>"}}
    bifrost_meter.py close RUN_ID   -> {"calls": n, "errors": n, "tokens": n, "cost": x, "s1_calls": n, "latency_ms": x}

**Why a key per run, not a tag.** The gateway refuses calls without a key (`enforce_auth_on_inference`), so every call
a run makes carries its own key, and the count cannot miss calls the run chose not to tag. A tag-only count can: on
2026-12-06 Claude Code made an untagged call at start-up. `close` deletes the key, so a late call from a finished run
is refused, not counted against the next run.

**What is counted** comes from the gateway's own log (its `logs` table, read-only), by the key's name:
- `calls`: System 2 calls, meaning every provider except the decision server's. This is the cell's metric;
- `s1_calls`: the decision server's calls;
- `errors`, `tokens` and `cost` are over System 2 only.

**Settings,** from the operator's environment (Morphogen runs the meter with it):
- `CASCODE_METER_GATEWAY`: the admin base URL (default `http://127.0.0.1:8080`);
- `CASCODE_METER_ADMIN_FILE`: a file holding `user:password` for the admin API. A run never gets it;
- `CASCODE_METER_LOGS_DB`: the gateway's `logs.db` (the SQLite logs store), opened read-only;
- `CASCODE_METER_ALLOW`: JSON `{provider: [models]}` the key may use. `"*"` is not a wildcard in a key's
  allowed models: name them, or use `regex:...`;
- `CASCODE_METER_S1_PROVIDER`: the provider bifrost forwards the decision server through (default `openai`);
- `CASCODE_METER_STATE`: where open leaves the key's id for close (default `~/.cache/cascode-meter`).

Standard library only. Verified against maximhq/bifrost:latest on 2026-12-06 (harness-spec M9 step 3 item 15).
"""
from __future__ import annotations

import base64
import json
import os
import re
import sqlite3
import sys
import time
import urllib.request
from pathlib import Path


def _settings() -> dict:
    return {"gateway": os.environ.get("CASCODE_METER_GATEWAY", "http://127.0.0.1:8080").rstrip("/"),
            "admin": Path(os.environ["CASCODE_METER_ADMIN_FILE"]).read_text().strip(),
            "logs": os.environ["CASCODE_METER_LOGS_DB"],
            "allow": json.loads(os.environ.get("CASCODE_METER_ALLOW") or "{}"),
            "s1": os.environ.get("CASCODE_METER_S1_PROVIDER", "openai"),
            "state": Path(os.environ.get("CASCODE_METER_STATE") or Path.home() / ".cache" / "cascode-meter")}


def _api(s: dict, method: str, path: str, body: dict | None = None) -> dict:
    req = urllib.request.Request(s["gateway"] + path, method=method,
                                 data=json.dumps(body).encode() if body is not None else None,
                                 headers={"content-type": "application/json",
                                          "authorization": "Basic " + base64.b64encode(s["admin"].encode()).decode()})
    with urllib.request.urlopen(req, timeout=20) as r:
        return json.loads(r.read() or b"{}")


def _name(run_id: str) -> str:
    if not re.fullmatch(r"[A-Za-z0-9_.-]{1,64}", run_id):
        raise SystemExit(f"bad run id {run_id!r}")
    return f"morphogen-run-{run_id}"


def open_run(run_id: str) -> dict:
    s = _settings()
    if not s["allow"]:
        raise SystemExit("CASCODE_METER_ALLOW names no provider: a key that allows nothing would refuse every call")
    vk = _api(s, "POST", "/api/governance/virtual-keys", {
        "name": _name(run_id), "description": "one judged run, counted by cascode's bifrost meter", "is_active": True,
        "provider_configs": [{"provider": p, "allowed_models": list(m), "key_ids": ["*"]} for p, m in s["allow"].items()],
    })["virtual_key"]
    s["state"].mkdir(parents=True, exist_ok=True)
    (s["state"] / f"{run_id}.json").write_text(json.dumps({"id": vk["id"], "name": vk["name"]}))
    return {"env": {"CASCODE_GATEWAY_KEY": vk["value"]}}


def _count(s: dict, name: str) -> tuple:
    q = """select provider = ?, count(*), count(*) filter (where status <> 'success'),
                  coalesce(sum(prompt_tokens), 0) + coalesce(sum(completion_tokens), 0),
                  coalesce(sum(cost), 0), coalesce(sum(latency), 0)
             from logs where virtual_key_name = ? group by provider = ?"""
    with sqlite3.connect(f"file:{s['logs']}?mode=ro", uri=True, timeout=10) as c:
        return tuple(sorted(c.execute(q, (s["s1"], name, s["s1"])).fetchall()))


def close_run(run_id: str, settle: float = 1.0, quiet: int = 3) -> dict:
    s = _settings()
    state = s["state"] / f"{run_id}.json"
    meta = json.loads(state.read_text())
    try:
        # The gateway writes its log in batches after the replies, so wait, then read until `quiet` reads agree
        # (the same rule as Substrate's meter, scripts/gateway.py meter_close).
        time.sleep(2)
        last, same, deadline = None, 0, time.monotonic() + 30
        while time.monotonic() < deadline:
            rows = _count(s, meta["name"])
            same = same + 1 if rows == last else 1
            last = rows
            if same >= quiet:
                break
            time.sleep(settle)
    finally:
        _api(s, "DELETE", f"/api/governance/virtual-keys/{meta['id']}")
        state.unlink(missing_ok=True)
    out = {"calls": 0, "errors": 0, "tokens": 0, "cost": 0.0, "latency_ms": 0.0, "s1_calls": 0}
    for is_s1, n, err, tok, cost, lat in last or ():
        if is_s1:
            out["s1_calls"] = n
        else:
            out.update(calls=n, errors=err, tokens=int(tok), cost=float(cost), latency_ms=float(lat))
    return out


def main(argv: list[str]) -> int:
    if len(argv) != 3 or argv[1] not in ("open", "close"):
        print(__doc__.splitlines()[2:4], file=sys.stderr)
        return 2
    print(json.dumps(open_run(argv[2]) if argv[1] == "open" else close_run(argv[2])))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
