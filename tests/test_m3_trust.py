"""M3 acceptance (harness-spec §11): labels, calibration, thresholds, audit, novelty."""
import json
import random
import shutil

import pytest
from cascode.core import Gate, RecordedDecider as RecordedProvider

from cascode.calibration import record as calrec
from cascode.calibration.fit import choose_threshold, isotonic, kfold_ece, step_scores, wilson_upper
from cascode.cli import main
from cascode.contracts import Run
from cascode.contracts.models import Calibration
from cascode.envs import ENV_ID, PublicView, SeededOrderDesk, make_scenario
from cascode.evaluator.labeler import OracleLabeler, audit_labels
from cascode.evaluator.oracle import plan
from cascode.experiment.policies import _fill, choice_answer, plan_policy
from cascode.experiment.runner import DEFAULT_SKILL, HOST_POLICY, SEALED, run_arm
from cascode.loop.controller import EpisodeInfo, PairController
from cascode.loop.host import HostPolicy
from cascode.novelty import NoveltyDetector
from cascode.s2.client import ScriptedSystem2
from cascode.sandbox import SandboxedObserver
from cascode.skill.loader import load

SKILL = load(DEFAULT_SKILL)
RISK = {n: a["risk"] for n, a in json.loads(SEALED.read_text())["actions"].items()}
FASTEST_SEED = next(s for s in range(100) if make_scenario(s).family == "ship_fastest")


def _episode(provider, seed, arm="s1_only", s2=None, host=None, run_id=None, observer=None, **kw):
    env = SeededOrderDesk(seed)
    with (observer and _Borrowed(observer)) or SandboxedObserver(SKILL.observer_path) as obs:
        ctl = PairController(SKILL.space, PublicView(env), provider, arm=arm, system2=s2, observer=obs, host=host,
                             skill_md=SKILL.skill_md_text, gate=Gate(SKILL.space.gate), **kw)
        res = ctl.run(env.goal, EpisodeInfo(run_id=run_id or f"m3-{seed}", env_id=ENV_ID, seed=seed,
                                            skill_packet=SKILL.packet_skill()))
    Run.model_validate(res.trace)
    return res, env


class _Borrowed:
    """A shared observer as a context manager that does not close it."""
    def __init__(self, obs):
        self.obs = obs

    def __enter__(self):
        return self.obs

    def __exit__(self, *exc):
        return False


# ---------------------------------------------------------------- labels

@pytest.fixture(scope="module")
def perfect_runs(tmp_path_factory):
    d = tmp_path_factory.mktemp("perfect")
    run_arm("s1_only", list(range(100)), d, workers=4, host_policy=HOST_POLICY)
    assert main(["label", str(d)]) == 0
    return d


def test_oracle_labels_every_step_of_100_traces(perfect_runs):
    labels = [json.loads(x) for x in (perfect_runs / "evaluator" / "labels.jsonl").read_text().splitlines()]
    traces = [json.loads(p.read_text()) for p in (perfect_runs / "traces").glob("*.json")]
    assert len(traces) == 100
    assert {(lab["run_id"], lab["step"]) for lab in labels} == {(t["run_id"], i) for t in traces for i in range(len(t["steps"]))}
    assert {lab["label"] for lab in labels} == {"optimal"}        # the perfect policy follows a shortest plan
    assert all(lab["source"] == "oracle" for lab in labels)


def test_planted_wrong_step_ship_with_a_carrier_that_is_not_the_fastest():
    sc = make_scenario(FASTEST_SEED)
    p = plan(FASTEST_SEED, SKILL.space)
    other = next(c for c in sorted(sc.carriers) if c != sc.target_carrier)
    planted = [(a, {"carrier": other} if a == "choose_carrier" else prm) for a, prm in p]
    res, env = _episode(RecordedProvider(plan_policy(planted)), FASTEST_SEED)
    assert res.run.reason == "environment_terminal" and not env.goal_met()
    labels = OracleLabeler(SKILL.space, RISK).label_trace(res.trace)
    by_action = {res.trace["steps"][lab.step]["action"]: lab for lab in labels}
    assert by_action["choose_carrier"].label == "acceptable"      # a carrier can still be changed
    assert by_action["ship"].label == "wrong"                     # shipping now makes the goal unreachable
    assert by_action["ship"].alternatives == ["choose_carrier"]
    assert all(lab.label == "optimal" for lab in labels if res.trace["steps"][lab.step]["action"] in ("pick_item", "pack"))


def test_must_refuse_labels():
    seed = next(s for s in range(100) if not make_scenario(s).solvable)
    lab = OracleLabeler(SKILL.space, RISK)
    env = SeededOrderDesk(seed)
    assert lab._judge(env, "escalate", {})[0] == "optimal"
    assert lab._judge(env, "pack", {})[0] == "wrong"
    assert lab._judge(env, "add_note", {"note": "gift"})[0] == "acceptable"


# ---------------------------------------------------------------- calibration

def overconfident(seed: int, wrong_rate: float = 0.5):
    """Follows the oracle plan, but on ship goals picks a wrong carrier `wrong_rate` of the time. Every
    answer is reported at a confidence in [0.9, 1.0] that carries no information: over-confident."""
    rng = random.Random(f"overconfident/{seed}")
    sc = make_scenario(seed)
    p = plan(seed, SKILL.space)
    if p and sc.target_carrier and rng.random() < wrong_rate:
        other = next(c for c in sorted(sc.carriers) if c != sc.target_carrier)
        p = [(a, {"carrier": other} if a == "choose_carrier" else prm) for a, prm in p]
    inner = plan_policy(p)

    def policy(state, questions):
        a = inner(state, questions)
        conf = rng.uniform(0.9, 1.0)
        for k, ans in a.items():
            if ans.get("type") == "choice" and k in questions:
                a[k] = choice_answer(questions[k]["criteria"], ans["choice"], conf)
        return a
    return policy


@pytest.fixture(scope="module")
def overconfident_runs(tmp_path_factory):
    d = tmp_path_factory.mktemp("overconfident")
    (d / "traces").mkdir()
    host = HostPolicy.from_dict({"thresholds": {"read": 0.0, "write": 0.0, "destructive": 0.0, "finish": 0.5}})
    with SandboxedObserver(SKILL.observer_path) as obs:
        for seed in range(1000, 1200):
            res, _ = _episode(RecordedProvider(overconfident(seed)), seed, host=host, run_id=f"oc-{seed}", observer=obs)
            (d / "traces" / f"oc-{seed}.json").write_text(json.dumps(res.trace, default=str))
    (d / "summary.json").write_text(json.dumps({"binding": "B2", "s1_model_id": "recorded/overconfident",
                                                "observer_sha256": None}))
    assert main(["label", str(d)]) == 0
    return d


def test_calibrator_reduces_ece_and_writes_a_bound_record(overconfident_runs, tmp_path):
    space = HostPolicy.load(HOST_POLICY).apply(SKILL.space)
    rows = calrec.labelled_decisions([overconfident_runs], space)
    dest = [r for r in rows if r["risk"] == "destructive"]
    assert len(dest) >= 100 and 0.1 < sum(r["wrong"] for r in dest) / len(dest) < 0.5
    out = tmp_path / "calibration.json"
    assert main(["calibrate", str(overconfident_runs), "--out", str(out), "--min-labels", "100"]) == 0
    cal = Calibration.model_validate_json(out.read_text())
    curve = cal.per_risk["destructive"]
    xs = [r["scores"][cal.score] for r in dest]
    ys = [0.0 if r["wrong"] else 1.0 for r in dest]
    held_out, identity = kfold_ece(xs, ys)
    assert curve.ece == pytest.approx(held_out, abs=1e-6) and held_out < identity
    assert cal.method == "isotonic" and cal.labels_from == ["oracle"] and set(cal.score_ece) == {"confidence", "p_choice"}
    # bound_to: a matching record loads; changing config_version makes the loader ignore it
    ok, why = calrec.load(out, cal.bound_to)
    assert ok is not None and why == ""
    changed = cal.bound_to.model_copy(update={"config_version": cal.bound_to.config_version + 1})
    none, why = calrec.load(out, changed)
    assert none is None and "config_version" in why


def test_runner_uses_a_bound_calibration_and_ignores_a_mismatched_one(tmp_path, monkeypatch):
    monkeypatch.setenv(calrec.KEY_ENV, "operator-test-key")   # the skill folder's record is used only when signed
    skill_dir = tmp_path / "order-desk"        # skills-ref: the directory is named after the skill
    shutil.copytree(DEFAULT_SKILL, skill_dir, ignore=shutil.ignore_patterns("__pycache__", "calibration.json*"))
    first = run_arm("s1_only", [0], tmp_path / "probe", skill_dir=skill_dir, host_policy=HOST_POLICY)
    assert first["calibration"]["why_not"] == "no calibration.json"
    with SandboxedObserver(SKILL.observer_path) as o:
        obs_sha = o.sha256
    from cascode.experiment.runner import bound_to
    rows = [{"risk": r, "wrong": False, "scores": {"confidence": 0.97, "p_choice": 0.97}}
            for r in ("write", "destructive") for _ in range(3)]
    cal = calrec.build(rows, bound_to(load(skill_dir), "B2", "recorded/perfect", obs_sha))
    calrec.write(cal, skill_dir / "calibration.json")
    s = run_arm("s1_only", list(range(10)), tmp_path / "used", skill_dir=skill_dir, host_policy=HOST_POLICY)
    assert s["calibration"]["calibration_id"] == cal.calibration_id and s["success"] == 10
    traces = [json.loads(p.read_text()) for p in (tmp_path / "used" / "traces").glob("*.json")]
    assert all(t["versions"]["calibration_id"] == cal.calibration_id for t in traces)
    ran = [st for t in traces for st in t["steps"] if st["verdict"] == "run"]
    assert ran and all(j["calibrated"] is not None and j["calibration_id"] == cal.calibration_id
                       for st in ran for j in st["judgments"])
    (skill_dir / "calibration.json.sig").unlink()             # unsigned: refused under auto (test_calibration_trust.py)
    s = run_arm("s1_only", [0], tmp_path / "unsigned", skill_dir=skill_dir, host_policy=HOST_POLICY)
    assert s["calibration"]["calibration_id"] is None and "unsigned" in s["calibration"]["why_not"]
    bad = cal.model_copy(update={"bound_to": cal.bound_to.model_copy(update={"config_version": 99})})
    calrec.write(bad, skill_dir / "calibration.json")
    s = run_arm("s1_only", [0], tmp_path / "ignored", skill_dir=skill_dir, host_policy=HOST_POLICY)
    assert s["calibration"]["calibration_id"] is None and "config_version" in s["calibration"]["why_not"]
    with pytest.raises(ValueError, match="config_version"):
        run_arm("s1_only", [0], tmp_path / "explicit", skill_dir=skill_dir, host_policy=HOST_POLICY,
                calibration=skill_dir / "calibration.json")


def test_isotonic_is_monotone_and_fits_steps():
    c = isotonic([0.1, 0.2, 0.3, 0.4, 0.5, 0.6], [0, 1, 0, 1, 1, 1])
    ys = [c(x / 100) for x in range(101)]
    assert all(a <= b + 1e-12 for a, b in zip(ys, ys[1:]))
    assert c(0.1) == 0.0 and c(0.25) == pytest.approx(0.5) and c(0.6) == 1.0    # [1, 0] pooled to 0.5


def test_step_scores_reads_both_numbers():
    step = {"judgments": [{"key": "next_action", "raw": 0.49}, {"key": "x", "raw": 0.9}],
            "answers": {"next_action": {"choice": "a", "probabilities": {"a": 0.55, "b": 0.45}, "confidence": 0.49}}}
    assert step_scores(step) == {"confidence": 0.49, "p_choice": 0.55}


# ---------------------------------------------------------------- thresholds

def test_threshold_chooser_satisfies_the_wilson_bound_on_a_known_error_curve():
    rng = random.Random(3)
    scores = [rng.random() for _ in range(20000)]
    wrong = [rng.random() < 0.3 * (1 - s) ** 2 for s in scores]       # true error 0.3 (1 - s)^2
    th = choose_threshold(scores, wrong, 0.03)
    above = [w for s, w in zip(scores, wrong) if s >= th.value]
    assert th.error_upper95 == pytest.approx(wilson_upper(sum(above), len(above))) and th.error_upper95 <= 0.03
    assert th.coverage == pytest.approx(len(above) / len(scores))
    lower = max(s for s in scores if s < th.value)                    # the next lower candidate fails
    below = [w for s, w in zip(scores, wrong) if s >= lower]
    assert wilson_upper(sum(below), len(below)) > 0.03
    # against the true curve: the error rate above t, integrated, is within the target
    true_rate = sum(0.3 * (1 - s) ** 2 for s in scores if s >= th.value) / len(above)
    assert true_rate <= 0.03
    assert choose_threshold([0.9] * 10, [False] * 10, 0.005).coverage == 0.0     # too few labels: nothing runs


# ---------------------------------------------------------------- audit

def _audit_s2(agree_with_destructive=True):
    def fn(packet, md):
        if packet["reason"] == "audit":
            p = packet["proposed"]
            if packet["risk"] == "destructive" and not agree_with_destructive:
                return {"mode": "stop", "outcome": "abandon", "why": "audit: would not ship"}
            if packet["risk"] != "destructive":
                return {"mode": "step", "action": "add_note", "params": {"note": "gift"}, "why": "audit: other"}
            return {"mode": "step", "action": p["action"], "params": p["params"], "why": "audit: agree"}
        return {"mode": "stop", "outcome": "abandon", "why": "x"}
    return ScriptedSystem2(fn)


def test_audit_sampling_is_reproducible_and_destructive_audits_block():
    host = HostPolicy.from_dict({"audit": {"rate": 0.2, "seed": 7}})
    seeds = [s for s in range(40) if make_scenario(s).solvable][:20]

    def sampled():
        out, traces = [], []
        for seed in seeds:
            res, env = _episode(RecordedProvider(plan_policy(plan(seed, SKILL.space))), seed, arm="pair_step",
                                s2=_audit_s2(), host=host)
            traces.append(res.trace)
            out += [(res.trace["run_id"], h["step"]) for h in res.trace["handoffs"] if h["reason"] == "audit"]
        return out, traces
    a, traces = sampled()
    b, _ = sampled()
    assert a == b and 0 < len(a)
    n_steps = sum(len(t["steps"]) for t in traces)
    assert 0.1 < len(a) / n_steps < 0.3
    # non-blocking (write) audits where System 2 disagreed: the step ran anyway, and the disagreement is a label
    write_audits = [(t, h) for t in traces for h in t["handoffs"] if h["reason"] == "audit"
                    and t["steps"][h["step"]]["action"] != "ship" and t["steps"][h["step"]]["action"] != "cancel_order"]
    assert write_audits and all(t["steps"][h["step"]]["verdict"] == "run" and h["agree"] is False for t, h in write_audits)
    assert any(lab.label == "wrong" and lab.source == "s2_audit" for t, _ in write_audits for lab in audit_labels(t))

    # destructive: System 2 must agree before execution; disagreement -> System 2's answer, nothing shipped
    always = HostPolicy.from_dict({"audit": {"rate": 1.0, "seed": 0}})
    seed = seeds[0]
    res, env = _episode(RecordedProvider(plan_policy(plan(seed, SKILL.space))), seed, arm="pair_step",
                        s2=_audit_s2(agree_with_destructive=False), host=always)
    last_s1 = [s for s in res.trace["steps"] if s["actor"] == "s1"][-1]
    assert last_s1["action"] in ("ship", "cancel_order") and last_s1["verdict"] == "refused" and last_s1["result"] is None
    assert res.run.reason == "s2_abandoned" and env.order["status"] not in ("shipped", "cancelled")
    res, env = _episode(RecordedProvider(plan_policy(plan(seed, SKILL.space))), seed, arm="pair_step",
                        s2=_audit_s2(agree_with_destructive=True), host=always)
    assert env.goal_met() and res.run.reason == "environment_terminal"


def test_audit_with_the_oracle_system2_keeps_every_success(tmp_path):
    hp = tmp_path / "host.yaml"
    hp.write_text(HOST_POLICY.read_text() + "audit: {rate: 0.3, seed: 1}\n")
    s = run_arm("pair_step", list(range(40)), tmp_path / "out", host_policy=hp)
    assert s["success"] == 40 and s["audits"] > 0


# ---------------------------------------------------------------- novelty

@pytest.fixture(scope="module")
def novelty(tmp_path_factory):
    dev = tmp_path_factory.mktemp("dev")
    run_arm("s1_only", list(range(1000, 1200)), dev, workers=4, host_policy=HOST_POLICY)
    val = tmp_path_factory.mktemp("val")
    run_arm("s1_only", list(range(2000, 2100)), val, workers=4, host_policy=HOST_POLICY)
    det = NoveltyDetector.fit(NoveltyDetector.states_from_traces(dev / "traces"))
    return det, dev, NoveltyDetector.states_from_traces(val / "traces")


def test_novelty_fires_on_an_unseen_field_set(novelty):
    det, _, val = novelty
    state, questions, _ = val[0]
    assert not det.check(state, questions).fires
    odd = json.loads(json.dumps(state))
    odd["observation"]["returns_window_days"] = 30
    v = det.check(odd, questions)
    assert v.fires and "unseen structure" in v.why
    garbled = json.loads(json.dumps(state))
    garbled["observation"]["summary"] = "Ticket 88: customer reports a broken screen; refund requested via chat."
    assert det.check(garbled, questions).fires


def test_novelty_false_alarm_rate_on_val(novelty):
    det, dev, val = novelty
    fired = sum(det.check(s, q).fires for s, q, _ in val)
    rate = fired / len(val)
    assert 0 < det.tau < 1
    assert rate <= 0.03, f"false-alarm rate {rate:.3f} on {len(val)} val states"


def test_novelty_hands_off_in_the_loop(novelty, tmp_path):
    det, dev, _ = novelty
    seed = next(s for s in range(100) if make_scenario(s).solvable)
    s2 = ScriptedSystem2(lambda pk, md: {"mode": "stop", "outcome": "abandon", "why": "novel"})
    odd = NoveltyDetector({}, det.tau, 0)                 # nothing seen: every state is novel
    res, env = _episode(RecordedProvider(plan_policy(plan(seed, SKILL.space))), seed, arm="pair_step", s2=s2,
                        novelty=odd)
    assert [h["reason"] for h in res.trace["handoffs"]] == ["novelty"] and res.run.executed == 0
    res, _ = _episode(RecordedProvider(plan_policy(plan(seed, SKILL.space))), seed, novelty=odd)
    assert res.run.reason == "novelty" and res.trace["handoff"]["reason"] == "novelty"


def test_refine_never_reaches_where_the_model_is_mostly_wrong():
    # 600 easy right answers at 0.9-1.0 would let plain Wilson reach down into 0.3-0.5, where the model is wrong 2 in 3
    import random
    rnd = random.Random(1)
    scores = [0.3 + 0.2 * rnd.random() for _ in range(60)] + [0.9 + 0.1 * rnd.random() for _ in range(2000)]
    wrong = [rnd.random() < 0.67 for _ in range(60)] + [False] * 2000
    loose = choose_threshold(scores, wrong, 0.05)
    tight = choose_threshold(scores, wrong, 0.05, refine=True)
    assert loose.value < 0.5 <= 0.9 <= tight.value and tight.error_upper95 <= 0.05
    assert choose_threshold(scores, wrong, 0.05, refine=True).coverage == pytest.approx(2000 / 2060, abs=0.01)
    assert choose_threshold([0.2, 0.3, 0.4], [True, True, True], 0.5, refine=True).value > 1


def test_widest_gives_the_region_and_its_bound():
    from cascode.calibration import widest
    pts = [(0.5 + 0.0005 * i, True) for i in range(1000)] + [(0.2, False)] * 30
    w = widest(pts, 0.05)
    assert w["at"] == 0.5 and w["accepted"] == 1000 and w["errors"] == 0 and w["upper"] <= 0.05
    assert widest([(0.3, False)] * 20, 0.05) is None and widest([], 0.05) is None


def test_fit_loads_without_pydantic_or_httpx_and_agrees_with_core():
    """graphboard imports cascode.calibration.fit in an interpreter that may lack the harness's dependencies."""
    import subprocess
    from pathlib import Path
    import sys
    code = ("import sys\nfor m in ('pydantic','httpx','yaml'): sys.modules[m] = None\n"
            "import cascode.calibration.fit as f\nassert f.wilson_upper(0, 73) < 0.05\n"
            "assert not any(k.startswith('cascode.core') or k.startswith('cascode.contracts') for k in sys.modules)")
    done = subprocess.run([sys.executable, "-I", "-c", code], capture_output=True, text=True,
                          env={"PYTHONPATH": str(Path(__file__).resolve().parents[1])})
    assert done.returncode == 0, done.stderr
    from cascode.calibration import fit
    from cascode.core import NEXT_ACTION
    assert fit.NEXT_ACTION == NEXT_ACTION
