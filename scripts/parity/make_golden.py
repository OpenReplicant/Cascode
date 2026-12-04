"""Golden outputs of upstream SystemOneHarness (e45a20d) for the parity tests (s1-specs/modules.md §0).

Run once, with upstream installed and before the switch:  .venv/bin/python scripts/parity/make_golden.py
Writes tests/fixtures/parity/*.json. Inputs are generated from fixed seeds, so the tests rebuild the
same inputs and compare s1pair.core's outputs with these files.
"""
import json
import random
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "tests"))
import parity_inputs as pi  # noqa: E402
from systemone_harness import ActionSpace, Gate, Observation, StateEncoder  # noqa: E402
from systemone_harness.trace import Run, Step  # noqa: E402

OUT = Path(__file__).resolve().parents[2] / "tests" / "fixtures" / "parity"


def compiled_dict(c):
    return {"questions": c.questions, "param_keys": c.param_keys, "stated_keys": c.stated_keys,
            "feasible": c.feasible, "omitted": c.omitted, "truncated": c.truncated}


def main():
    OUT.mkdir(parents=True, exist_ok=True)
    # the order desk world along random walks (before the switch this is upstream's OrderWorkflow underneath)
    walks = pi.order_desk_walks()
    (OUT / "order_desk_walks.json").write_text(json.dumps(
        {"full": walks[:10], "sha256": {str(w["seed"]): pi.digest(w) for w in walks}}, sort_keys=True))
    compiles, gates = [], []
    rng = random.Random(7)
    for name, space_dict in pi.spaces().items():
        space = ActionSpace.from_dict(space_dict)
        for i, cands in enumerate(pi.candidate_sets()):
            c = space.compile(cands, disabled=pi.disabled_for(i))
            compiles.append({"space": name, "i": i, "out": compiled_dict(c), "to_dict": space.to_dict()})
            for j in range(3):
                answers = pi.random_answers(c.questions, rng)
                v = Gate(space.gate).judge(answers, c, space)
                gates.append({"space": name, "i": i, "j": j, "answers": answers, "out": v.__dict__})
    (OUT / "compile.json").write_text(json.dumps(compiles))   # key order kept: it is what the wire sends
    (OUT / "gate.json").write_text(json.dumps(gates, sort_keys=True, default=str))
    enc = []
    for k, (goal, obs, steps, mem, budget, hist) in enumerate(pi.encoder_cases()):
        e = StateEncoder(budget_tokens=budget, history_steps=hist, instructions="Be careful.")
        r = e.encode(goal, Observation(**obs), [Step(**s) for s in steps], mem, "task text" if k % 2 else "")
        enc.append({"k": k, "state": r.state, "tokens": r.tokens, "truncations": r.truncations})
    (OUT / "encoder.json").write_text(json.dumps(enc))
    runs = []
    for k, (run_kw, steps) in enumerate(pi.run_cases()):
        run = Run(**run_kw)
        run.steps = [Step(**s) for s in steps]
        d = run.to_dict()
        runs.append({"k": k, "out": d, "lines": [s.line() for s in run.steps]})
    (OUT / "trace.json").write_text(json.dumps(runs, sort_keys=True, default=str))
    print("wrote", sorted(p.name for p in OUT.iterdir()))


if __name__ == "__main__":
    main()
