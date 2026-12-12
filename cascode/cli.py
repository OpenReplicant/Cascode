"""`cascode run --arm s1_only|s2_only --seeds 0-99` and helpers.

Offline by default (recorded System 1, scripted System 2). `--live` calls models over OpenRouter;
keys come from the environment or `--env-file` (values are never printed).
"""
from __future__ import annotations

import argparse
import json
import sys

from pathlib import Path

from .experiment.runner import (DEFAULT_S1_MODEL, DEFAULT_S2_MODEL, DEFAULT_SKILL, HOST_POLICY, POLICIES, SEALED,
                                ContractTestFailure, load_env_file, parse_seeds, run_arm)
from .skill.loader import StaleSkillError


def main(argv: list[str] | None = None) -> int:
    argv = sys.argv[1:] if argv is None else argv
    if argv[:1] == ["mcp"]:                     # the harness as an MCP server (cascode/mcp_server.py)
        from .mcp_server import main as mcp_main
        return mcp_main(argv[1:])
    if argv[:1] == ["hook"]:                    # Claude Code UserPromptSubmit hook (cascode/hook.py)
        from .hook import main as hook_main
        return hook_main()
    ap = argparse.ArgumentParser(prog="cascode")
    sub = ap.add_subparsers(dest="cmd", required=True)
    sub.add_parser("hook", help="Claude Code prompt hook: the skills and their recent decisions, as context")
    sub.add_parser("mcp", help="the harness as an MCP server: an agent grows and uses skills (cascode mcp --help)")
    r = sub.add_parser("run", help="run an experiment arm over seeds")
    r.add_argument("--arm", default="s1_only", choices=["s1_only", "s2_only", "pair_step", "pair_hint"])
    r.add_argument("--seeds", default="0-99")
    r.add_argument("--policy", default="perfect", choices=POLICIES, help="recorded System 1 policy (offline)")
    r.add_argument("--live", action="store_true", help="call live models (needs OPENROUTER_API_KEY)")
    r.add_argument("--s1-model", default=DEFAULT_S1_MODEL, help="System 1 model id")
    r.add_argument("--s1-wire", default="decisions", choices=["decisions", "chat", "local", "systemone"],
                   help="decisions: OpenRouter /api/alpha/decisions (B1); chat: a chat LLM prompted into the contract (B6); "
                   "local: llama-server letter logprobs (B7), --s1-model = server URL; "
                   "systemone: a local decision server's /v1/systemone (B1), --s1-model = base URL")
    r.add_argument("--s2-model", default=DEFAULT_S2_MODEL,
                   help="OpenRouter chat model id, or claude-code/<haiku|sonnet|opus> for a Claude Code session on your plan")
    r.add_argument("--env-file", default=None, help="load KEY=VALUE lines (e.g. .env) before a live run")
    r.add_argument("--workers", type=int, default=1, help="episodes in parallel")
    r.add_argument("--stop-early", choices=("auto", "yes", "no"), default="auto",
                   help="stop when the run monitor sees a systematic failure (auto: live runs only)")
    r.add_argument("--skill", default=str(DEFAULT_SKILL))
    r.add_argument("--out", default="runs/latest")
    r.add_argument("--max-steps", type=int, default=40)
    r.add_argument("--host-policy", default=None, help="host policy YAML (e.g. sealed/host-policy.yaml); "
                   "sets thresholds, risk floors, approvals and budgets for every arm")
    r.add_argument("--calibration", default="auto",
                   help="auto (the skill's calibration.json if bound to this run), none, or a path")
    r.add_argument("--profile", default=None, help="a Python file whose cascade(env) composes System 1's tiers "
                   "(trusted host code; core/compose.py). Its description and hash go in the traces and bind the calibration")
    r.add_argument("--novelty-from", default=None, help="a run directory (dev seeds) to fit the novelty detector on")
    lb = sub.add_parser("label", help="oracle step labels for run directories (writes <run>/evaluator/labels.jsonl)")
    lb.add_argument("runs", nargs="+")
    lb.add_argument("--skill", default=str(DEFAULT_SKILL))
    lg = sub.add_parser("ledger", help="fit the evidence ledger of a cascade (counts per situation and tier) from labelled run "
                                       "directories; the file a situation router reads")
    lg.add_argument("run_dirs", nargs="+")
    lg.add_argument("--out", required=True)
    lg.add_argument("--source", default="oracle")
    c = sub.add_parser("calibrate", help="fit a calibration record from labelled run directories, or from a "
                                         "labelled-decision file (--decisions with --bound-to)")
    c.add_argument("runs", nargs="*")
    c.add_argument("--decisions", default=None, help="JSONL of labelled decisions; no run directory needed")
    c.add_argument("--bound-to", default=None, help="with --decisions: JSON {binding, model, config_version, "
                   "config_sha256, observer_sha256, skill_md_sha256}")
    c.add_argument("--skill", default=str(DEFAULT_SKILL))
    c.add_argument("--host-policy", default=str(HOST_POLICY), help="risk floors decide each step's risk level")
    c.add_argument("--source", default=None, choices=["oracle", "replay", "human", "s2_audit"],
                   help="label source to fit on (runs: default oracle; --decisions: the file's only source)")
    c.add_argument("--out", default=None, help="default: <skill>/calibration.json")
    c.add_argument("--binding", default=None, help="default: from the runs' summary.json")
    c.add_argument("--model", default=None, help="default: s1_model_id from the runs' summary.json")
    c.add_argument("--min-labels", type=int, default=200)
    e = sub.add_parser("experiment", help="arms x threshold grid with report.json, report.md, curve.csv")
    e.add_argument("--arms", default="s1_only,s2_only,pair_step,pair_hint")
    e.add_argument("--seeds", default="0-19")
    e.add_argument("--grid", default="0.3,0.4,0.5,0.6,0.7,0.8,0.9,0.95",
                   help="thresholds; each sets read, write and destructive to that value")
    e.add_argument("--policy", default="noisy", choices=POLICIES)
    e.add_argument("--host-policy", default=str(HOST_POLICY))
    e.add_argument("--out", default="runs/experiment")
    e.add_argument("--workers", type=int, default=1)
    e.add_argument("--live", action="store_true")
    e.add_argument("--s1-model", default=DEFAULT_S1_MODEL)
    e.add_argument("--s1-wire", default="decisions", choices=["decisions", "chat", "local", "systemone"])
    e.add_argument("--s2-model", default=DEFAULT_S2_MODEL)
    e.add_argument("--env-file", default=None)
    e.add_argument("--calibrate-from", default=None,
                   help="comma-separated labelled dev run dirs: the grid becomes target errors ε, calibrated per point")
    e.add_argument("--min-labels", type=int, default=200)
    v = sub.add_parser("serve", help="the harness as a service: POST /v1/s1/decide, /v1/s1/outcome")
    v.add_argument("--skill", default=DEFAULT_SKILL)
    v.add_argument("--arm", default="pair_step", choices=["s1_only", "pair_step"])
    v.add_argument("--s1-wire", default="systemone", choices=["decisions", "chat", "local", "systemone"])
    v.add_argument("--s1-model", default="http://127.0.0.1:8092")
    v.add_argument("--s2-model", default=DEFAULT_S2_MODEL)
    v.add_argument("--calibration", default="auto", help="auto, none, or a path")
    v.add_argument("--host-policy", default=None)
    v.add_argument("--out", default="runs/serve")
    v.add_argument("--host", default="127.0.0.1", help="default 127.0.0.1; any other address needs CASCODE_SERVE_TOKEN "
                                                     "(callers send Authorization: Bearer <token>)")
    v.add_argument("--port", type=int, default=8095, help="default 8095")
    v.add_argument("--env-file", default=None)
    ns = sub.add_parser("new-skill", help="write a new skill: from an environment's sealed map and oracle (--env), "
                                          "or a request skill from --action flags")
    ns.add_argument("name")
    ns.add_argument("--env", default=None, help="environment id (see `cascode envs`)")
    ns.add_argument("--action", action="append", default=[], metavar="NAME:RISK[:DESCRIPTION]",
                    help="a request skill's actions (without --env)")
    ns.add_argument("--description", default=None)
    ns.add_argument("--instructions", default=None, help="how to decide, in plain words (the reflex's instructions)")
    ns.add_argument("--out", default="skills", help="the folder the skill is written into (default: skills)")
    sg = sub.add_parser("sign-calibration", help="sign a calibration.json you have reviewed with CASCODE_CALIBRATION_KEY "
                                              "(writes <file>.sig; an unsigned record in a skill folder is not used)")
    sg.add_argument("path")
    sg.add_argument("--env-file", default=None, help="read CASCODE_CALIBRATION_KEY from this file (e.g. .env)")
    pn = sub.add_parser("pin", help="record the hashes of a standard skill's files, after you have reviewed them")
    pn.add_argument("skill")
    sk = sub.add_parser("skillrun", help="a Morphogen workload for a skill: System 1 alone decides every case in "
                                         "$MORPHOGEN_INPUTS/cases.jsonl with the skill in SKILL_DIR (labels stay with the scorer)")
    sk.add_argument("skill_dir")
    sub.add_parser("envs", help="list the environments the runner can drive, and where each comes from")
    s = sub.add_parser("schemas", help="write the c0 JSON Schemas")
    s.add_argument("--out", default="schemas/c0")
    a = ap.parse_args(argv)
    if a.cmd == "new-skill":
        return _new_skill(a)
    if a.cmd == "sign-calibration":
        from .calibration import record
        if a.env_file:
            load_env_file(a.env_file)
        if record._key() is None:
            print(f"refused: {record.KEY_ENV} is not set", file=sys.stderr)
            return 2
        try:
            record.Calibration.model_validate_json(Path(a.path).read_text())      # sign only a valid record
            sig = record.sign(a.path)
        except (OSError, ValueError) as exc:
            print(f"refused: {exc}", file=sys.stderr)
            return 2
        print(f"wrote {sig}")
        return 0
    if a.cmd == "pin":
        from .skill import standard
        try:
            p = standard.write_pins(Path(a.skill))
        except ValueError as exc:
            print(f"refused: {exc}", file=sys.stderr)
            return 2
        print(f"wrote {p}")
        return 0
    if a.cmd == "skillrun":
        from .skillrun import main as skillrun
        return skillrun([a.skill_dir])
    if a.cmd == "envs":
        from .experiment.envkit import available
        for name, source in sorted(available().items()):
            print(f"{name:14} {source}")
        return 0
    if a.cmd == "schemas":
        from .contracts.export import write
        for p in write(a.out):
            print(p)
        return 0
    if a.cmd == "label":
        return _label(a)
    if a.cmd == "ledger":
        from .calibration.ledger import fit_ledger
        led, seen = fit_ledger(a.run_dirs, a.source)
        Path(a.out).write_text(led.to_json() + "\n")
        print(f"{a.out}: {seen['counted']} counted of {seen['steps']} System 1 steps "
              f"({seen['no_tier']} without a tier, {seen['unknown']} ungraded)")
        return 0
    if a.cmd == "calibrate":
        return _calibrate(a)
    if a.cmd == "experiment":
        return _experiment(a)
    if a.cmd == "serve":
        return _serve(a)
    if a.live and a.env_file:
        print(f"loaded from {a.env_file}: {', '.join(load_env_file(a.env_file)) or '(nothing new)'}", file=sys.stderr)
    try:
        summary = run_arm(a.arm, parse_seeds(a.seeds), a.out, policy=a.policy, skill_dir=a.skill, live=a.live,
                          s1_model=a.s1_model, s2_model=a.s2_model, max_steps=a.max_steps, workers=a.workers,
                          s1_wire=a.s1_wire, host_policy=a.host_policy,
                          calibration=None if a.calibration == "none" else a.calibration, novelty_from=a.novelty_from,
                          stop_early=None if a.stop_early == "auto" else a.stop_early == "yes", profile=a.profile)
    except (StaleSkillError, ContractTestFailure) as exc:
        print(f"refused: {exc}", file=sys.stderr)
        return 3
    print(json.dumps({k: v for k, v in summary.items() if k not in ("contract_tests", "skill")}, indent=1))
    return 0


def _experiment(a) -> int:
    from .experiment.grid import run_grid
    if a.live and a.env_file:
        print(f"loaded from {a.env_file}: {', '.join(load_env_file(a.env_file)) or '(nothing new)'}", file=sys.stderr)
    grid = [float(x) for x in a.grid.split(",") if x.strip()]
    kw = dict(policy=a.policy, workers=a.workers, calibration=None)
    if a.live:
        kw.update(live=True, s1_model=a.s1_model, s1_wire=a.s1_wire, s2_model=a.s2_model)
    rep = run_grid([x.strip() for x in a.arms.split(",")], parse_seeds(a.seeds), grid, a.out,
                   host_policy=a.host_policy, min_labels=a.min_labels,
                   calibrate_from=a.calibrate_from.split(",") if a.calibrate_from else None, **kw)
    print((Path(a.out) / "report.md").read_text())
    return 0 if rep["rows"] else 1


def _label(a) -> int:
    from .evaluator.labeler import label_run_dir
    from .skill.loader import load
    from .experiment.envkit import for_skill
    skill = load(a.skill)
    kit = for_skill(skill)
    risk = {n: x["risk"] for n, x in json.loads(kit.sealed_path.read_text())["actions"].items()}
    for d in a.runs:
        print(d, json.dumps(label_run_dir(d, skill.space, risk, kit)))
    return 0


def _new_skill(a) -> int:
    from .skill.scaffold import cases_from_oracle, write_skill
    description = a.description or f"Decides the next step in {a.env or a.name}, and hands over when unsure."
    instructions = a.instructions or "Choose the action that moves toward the goal. When the situation is unclear " \
                                     "or the goal cannot be met safely, escalate."
    try:
        if a.env:
            from .core import ActionSpace
            from .experiment.envkit import get
            kit = get(a.env)
            sealed = json.loads(kit.sealed_path.read_text())
            full = kit.actions() if kit.actions else {}      # the environment's own declarations, if it has them
            actions = [{"name": n, "risk": x["risk"], "params": list(x.get("params") or []),
                        "description": (full.get(n) or {}).get("description") or x.get("description") or n.replace("_", " "),
                        **({"param_specs": full[n].get("params") or {}} if n in full else {})}
                       for n, x in sealed["actions"].items()]
            space = ActionSpace.from_dict({"instructions": instructions, "actions": {
                x["name"]: {"risk": x["risk"], "description": x["description"],
                            **({"params": x.get("param_specs") or {p: {"from": p} for p in x["params"]}}
                               if x["params"] else {})}
                for x in actions}})
            seeds = range(kit.sample_seeds.start, kit.sample_seeds.start + 200)
            cases = cases_from_oracle(kit.env_id, seeds, kit.goal_for_seed, kit.oracle_plan, space)
            d = write_skill(Path(a.out), a.name, description, instructions, actions,
                            environment={"id": kit.env_id, "kind": "plugin", "ref": available_ref(kit.env_id)},
                            cases=cases, author="cascode new-skill")
        else:
            if not a.action:
                print("refused: give --env ID, or one --action NAME:RISK[:DESCRIPTION] per action", file=sys.stderr)
                return 2
            actions = []
            for spec in a.action:
                name, _, rest = spec.partition(":")
                risk, _, desc = rest.partition(":")
                actions.append({"name": name, "risk": risk or "write", "description": desc or name})
            d = write_skill(Path(a.out), a.name, description, instructions, actions, author="cascode new-skill")
    except ValueError as exc:
        print(f"refused: {exc}", file=sys.stderr)
        return 2
    print(f"wrote {d}: SKILL.md, system1.yaml (system1-skills v0, with x-cascode), observers/, scripts/"
          + (", triggers.yaml, evals/cases.jsonl" if a.env else "") + ". Read them, edit, `cascode pin` them, then:")
    print(f"  cascode run --arm s1_only --skill {d} --seeds 0-9 --policy perfect --out runs/{a.name}-check"
          if a.env else f"  agentskills validate {d}")
    return 0


def available_ref(env_id: str) -> str:
    from .experiment.envkit import available
    return available().get(env_id, "")


def _calibrate(a) -> int:
    from .calibration import record
    if a.decisions:
        return _calibrate_decisions(a, record)
    if not a.runs:
        print("refused: give run directories, or --decisions FILE --bound-to FILE", file=sys.stderr)
        return 2
    a.source = a.source or "oracle"
    from .experiment.runner import bound_to
    from .loop.host import HostPolicy
    from .skill.loader import load
    skill = load(a.skill)
    space = HostPolicy.load(a.host_policy).apply(skill.space)
    ids = set()
    for d in a.runs:
        sm = json.loads((Path(d) / "summary.json").read_text())
        ids.add((sm.get("binding"), sm.get("s1_model_id") or sm.get("s1_model"), sm.get("observer_sha256"),
                    (sm.get("cascade") or {}).get("hash")))
    if len(ids) != 1 and not (a.binding and a.model):  # (a composition that differs is a different System 1)
        print(f"refused: runs come from more than one System 1 ({sorted(map(str, ids))}); pass --binding and --model",
              file=sys.stderr)
        return 2
    binding, model, obs_sha, cascade_hash = next(iter(ids))
    if obs_sha is None:
        from .sandbox import SandboxedObserver
        with SandboxedObserver(skill.observer_path) as o:
            obs_sha = o.sha256
    rows = record.labelled_decisions(a.runs, space, a.source)
    cal = record.build(rows, bound_to(skill, a.binding or binding, a.model or model, obs_sha, cascade_hash), source=a.source,
                       min_labels=a.min_labels)
    out = record.write(cal, a.out or skill.calibration_path)
    print(json.dumps({"out": str(out), "rows": len(rows), "score": cal.score, "score_ece": cal.score_ece,
                      "per_risk": {k: {"n": v.n_labels, "ece": v.ece} for k, v in cal.per_risk.items()},
                      "thresholds": {k: v.model_dump() for k, v in cal.thresholds.items()},
                      "bound_to": cal.bound_to.model_dump()}, indent=1))
    return 0


def _calibrate_decisions(a, record) -> int:
    from .contracts.models import BoundTo
    if a.runs or not a.bound_to or not a.out:
        print("refused: --decisions takes no run directories and needs --bound-to and --out", file=sys.stderr)
        return 2
    try:
        rows, counts = record.decisions_from_file(a.decisions, a.source)
        bound = BoundTo.model_validate_json(Path(a.bound_to).read_text())
    except (ValueError, OSError) as exc:
        print(f"refused: {exc}", file=sys.stderr)
        return 2
    cal = record.build(rows, bound, source=counts["source"], min_labels=a.min_labels)
    out = record.write(cal, a.out)
    print(json.dumps({"out": str(out), "counts": counts, "score": cal.score, "score_ece": cal.score_ece,
                      "per_risk": {k: {"n": v.n_labels, "ece": v.ece} for k, v in cal.per_risk.items()},
                      "thresholds": {k: v.model_dump() for k, v in cal.thresholds.items()}}, indent=1))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())


def _serve(a) -> int:
    import os
    import uvicorn
    from .experiment.runner import make_s1, make_s2, s1_model_id
    from .loop.host import HostPolicy
    from .serve import TOKEN_ENV, DecisionService, app, check_bind
    if a.env_file:
        print(f"loaded from {a.env_file}: {', '.join(load_env_file(a.env_file)) or '(nothing new)'}", file=sys.stderr)
    token = os.environ.get(TOKEN_ENV) or None
    try:
        check_bind(a.host, token)
    except ValueError as exc:
        print(f"refused: {exc}", file=sys.stderr)
        return 2
    provider, binding = make_s1(a.s1_wire, a.s1_model)
    system2 = make_s2(a.s2_model) if a.arm == "pair_step" else None
    svc = DecisionService(a.skill, a.out, provider=provider, system2=system2, arm=a.arm, binding=binding,
                          model_id=s1_model_id(True, a.s1_wire, a.s1_model, "", provider),
                          calibration=None if a.calibration == "none" else a.calibration,
                          host=HostPolicy.load(a.host_policy) if a.host_policy else None)
    print(json.dumps(svc.health()), file=sys.stderr)
    try:
        uvicorn.run(app(svc, token), host=a.host, port=a.port, log_level="warning")
    finally:
        svc.close()
    return 0
