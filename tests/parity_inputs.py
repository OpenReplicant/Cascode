"""Deterministic inputs shared by scripts/parity/make_golden.py and tests/test_core_parity.py."""
import copy
import random

import yaml

from pathlib import Path

REPO = Path(__file__).resolve().parents[1]
ODESK = {
    "instructions": "Run the order desk.",
    "actions": {
        "pick_item": {"description": "Pick one item.", "risk": "write",
                      "params": {"item": {"from": "unpicked_items", "instructions": "Which item?"}}},
        "pack": {"description": "Pack.", "risk": "write"},
        "choose_carrier": {"description": "Choose a carrier.", "risk": "write",
                           "params": {"carrier": {"from": "carriers"}}},
        "ship": {"description": "Ship.", "risk": "destructive"},
        "cancel_order": {"description": "Cancel.", "risk": "destructive",
                         "params": {"reason": {"choices": {"fraud": "fraud", "customer_request": "asked"},
                                               "instructions": "Why?"}}},
        "add_note": {"description": "Note.", "risk": "read", "params": {"note": {"choices": ["gift", "delay"]}}},
    },
    "gate": {"read": 0.5, "write": 0.6, "destructive": 0.8, "finish": 0.5},
}
EXOTIC = {
    "instructions": "Every parameter kind.",
    "escalate": False,
    "guards": {"risky": {"instructions": "Is this risky?"}, "mood": {"type": "score", "instructions": "Mood?",
                                                                     "criteria": ["low", "high"]}},
    "actions": {
        "tune": {"description": "Tune it.", "risk": "read",
                 "params": {"level": {"levels": ["low", "mid", "high"]}, "loud": {"flag": True},
                            "target": {"from": "targets", "optional": True, "default": "all"}}},
        "wide": {"description": "Choose among many.", "risk": "destructive",
                 "params": {"x": {"from": "many"}}},
    },
}


def spaces() -> dict:
    out = {"odesk": copy.deepcopy(ODESK), "exotic": copy.deepcopy(EXOTIC)}
    for skill in ("order-desk", "babyai"):
        from cascode.skill.standard import config_dict, read_manifest
        cfg = config_dict(read_manifest(REPO / "skills" / skill))
        out[skill] = {k: v for k, v in cfg.items() if k in ("instructions", "gate", "actions", "escalate", "guards")}
    return out


def candidate_sets() -> list[dict]:
    rng = random.Random(3)
    out = [{}]
    for i in range(30):
        c = {}
        if rng.random() < 0.8:
            c["carriers"] = {f"c{j}": f"carrier {j}" for j in range(rng.randint(1, 4))}
        if rng.random() < 0.6:
            c["unpicked_items"] = [f"item {j}" for j in range(rng.randint(0, 3))]
        if rng.random() < 0.5:
            c["targets"] = [f"t{j}" for j in range(rng.randint(1, 3))]
        if rng.random() < 0.3:
            c["many"] = [str(j) for j in range(rng.choice([3, 300]))]
        out.append(c)
    return out


def disabled_for(i: int) -> set:
    return {"pack", "tune"} if i % 7 == 3 else set()


def random_answers(questions: dict, rng: random.Random) -> dict:
    a = {}
    for k, q in questions.items():
        t = q["type"]
        if t == "choice":
            crit = list(q["criteria"])
            if k == "next_action" and rng.random() < 0.1:
                crit = crit + ["not_offered"]
            pick = rng.choice(crit)
            probs = {c: round(rng.random(), 3) for c in crit[:6]}
            ans = {"type": "choice", "choice": pick, "probabilities": probs, "confidence": round(rng.random(), 3)}
            if rng.random() < 0.2:
                del ans["probabilities"]
            a[k] = ans
        elif t == "noul":
            a[k] = {"type": "noul", "noul": round(rng.random(), 3)}
        else:
            levels = q.get("criteria") or ["a", "b"]
            if rng.random() < 0.5:
                a[k] = {"type": "score", "probabilities": {str(i): round(rng.random(), 3) for i in range(len(levels))},
                        "legend": {str(i): l for i, l in enumerate(levels)}}
            else:
                a[k] = {"type": "score", "score": 1, "confidence": round(rng.random(), 3)}
        if rng.random() < 0.05:
            a.pop(k)
    return a


def _step(i, verdict, text="ok", note=""):
    return {"index": i, "started_at": 1.0 + i, "state": {}, "state_tokens": 3, "questions": {}, "answers": {
        "next_action": {"probabilities": {"a": 0.6, "b": 0.3, "c": 0.1}}},
        "action": "pick_item" if verdict != "escalate" else "escalate", "params": {"item": f"thing {i}"},
        "action_confidence": 0.6, "weakest": 0.4, "threshold": 0.7, "verdict": verdict,
        "result": {"text": text} if verdict == "run" else None, "latency_ms": 5, "usage": {}, "served_model": "m",
        "request_id": f"r{i}", "note": note}


def encoder_cases() -> list:
    rng = random.Random(11)
    out = []
    for k in range(40):
        n = rng.randint(0, 20)
        verdicts = ["run", "run", "refused", "finish", "escalate"]
        steps = [_step(i, rng.choice(verdicts), "x" * rng.randint(0, 400), rng.choice(["", "why"])) for i in range(n)]
        obs = {"text": "y" * rng.choice([10, 1500, 3000]),
               "fields": {f"f{j}": "z" * rng.randint(1, 900) for j in range(rng.randint(0, 5))}}
        mem = {"hint": "w" * rng.randint(1, 600)} if rng.random() < 0.4 else None
        out.append(("Do the thing " + str(k), obs, steps, mem, rng.choice([60, 200, 500, 1200, 24000]),
                    rng.choice([0, 3, 8])))
    return out


def run_cases() -> list:
    out = []
    for status, reason in [("completed", "goal_reached"), ("completed", "finish_insisted"),
                           ("completed", "environment_terminal"), ("completed", "other"), ("incomplete", "max_steps"),
                           ("incomplete", "timeout"), ("incomplete", "no_confident_action"),
                           ("incomplete", "repeated_action"), ("incomplete", "escalation_requested"),
                           ("incomplete", "s2_invalid"), ("cancelled", ""), ("failed", "provider_error"),
                           ("in_progress", "")]:
        for n in (0, 1, 3):
            kw = {"goal": "g", "status": status, "reason": reason, "started_at": 5.0, "finished_at": 6.0,
                  "error": "boom" if status == "failed" and n == 3 else None,
                  "handoff": {"x": 1} if n == 1 else None}
            out.append((kw, [_step(i, ["run", "refused", "finish"][i % 3]) for i in range(n)]))
    return out


def digest(obj) -> str:
    import hashlib
    import json
    return hashlib.sha256(json.dumps(obj, sort_keys=True, default=str).encode()).hexdigest()


def order_desk_walks() -> list:
    """Observations and results of the order desk along random action sequences, 200 seeds."""
    from cascode.envs.seeded_order_desk import SeededOrderDesk
    rng = random.Random(5)
    out = []
    for seed in list(range(0, 100)) + list(range(1000, 1100)):
        env = SeededOrderDesk(seed)
        rec = {"seed": seed, "obs": [env.observe().to_dict()], "raw": [env.raw()], "res": []}
        for _ in range(rng.randint(3, 12)):
            o = env.order
            action = rng.choice(["pick_item", "pick_item", "pack", "choose_carrier", "ship", "cancel_order",
                                 "add_note", "bogus"])
            params = {}
            if action == "pick_item":
                params = {"item": rng.choice([i["name"] for i in o["items"]] + ["nothing"])}
            elif action == "choose_carrier":
                params = {"carrier": rng.choice(sorted(env.carriers) + ["Zephyr Post"])}
            elif action == "cancel_order":
                params = {"reason": rng.choice(["fraud", "out_of_stock"])}
            elif action == "add_note":
                params = {"note": rng.choice(["gift", "delay"])}
            r = env.execute(action, params)
            rec["res"].append({"action": action, "params": params, "out": r.to_dict()})
            rec["obs"].append(env.observe().to_dict())
            rec["raw"].append(env.raw())
        rec["final_snapshot"] = env.snapshot()
        out.append(rec)
    return out
