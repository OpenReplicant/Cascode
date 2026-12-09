"""The `tau2-retail-pair` cell's scorer (scripts/morphogen/tau2_score.py) replays τ²'s own record of a run, saved
without its reward (envs/tau2_retail.py, CASCODE_TAU2_SIMS), and agrees with the reward the environment reported."""
import importlib.util
import json
from pathlib import Path

import pytest

pytest.importorskip("tau2")

from cascode.experiment.runner import run_arm  # noqa: E402

ROOT = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location("tau2_score", ROOT / "scripts/morphogen/tau2_score.py")
ts = importlib.util.module_from_spec(spec)
spec.loader.exec_module(ts)


def test_the_scorer_imports_nothing_of_the_harness():
    assert "cascode" not in (ROOT / "scripts/morphogen/tau2_score.py").read_text().split('"""', 2)[2]


@pytest.mark.slow
def test_replayed_reward_matches_the_run(tmp_path, monkeypatch):
    """Gold actions then τ²'s stop: the environment's reward and the scorer's replay must agree (and be 1);
    the record with one write dropped must replay to 0."""
    from cascode.envs.tau2_retail import Tau2Retail, gold_actions
    monkeypatch.setenv("CASCODE_TAU2_USER_MOCK", "Hi, I need help with order #W2378156.")
    monkeypatch.setenv("CASCODE_TAU2_SIMS", str(tmp_path / "sims"))
    seed = 1000
    env = Tau2Retail(seed)
    env.reset()
    for name, args in gold_actions(seed):
        env.execute(name, args)
    env.execute("done", {})                       # τ²'s stop tool: the episode ends and the record is saved
    assert env._terminal and env.reward_total() == 1.0
    rec = json.loads((tmp_path / "sims" / f"{seed}.json").read_text())
    assert "reward_info" not in rec["simulation"]
    line = json.dumps({"case": str(seed), "group": str(seed), "simulation": rec["simulation"]})
    r = ts.score([line], [str(seed), "1001"])
    assert r["per_case"][str(seed)]["solved"] == 1 and r["per_case"]["1001"]["solved"] == 0
    # the record with its write removed replays to 0: the scorer recomputes, it does not trust the record
    sim = dict(rec["simulation"])
    ids = {c["id"] for m in sim["messages"] for c in (m.get("tool_calls") or [])
           if c["name"] == "exchange_delivered_order_items"}
    sim["messages"] = [m for m in sim["messages"]
                       if not ({c["id"] for c in (m.get("tool_calls") or [])} & ids) and m.get("id") not in ids]
    from tau2.domains.retail.environment import get_tasks
    assert ids and ts.reward(rec["simulation"], get_tasks("train")[0]) == 1.0
    assert ts.reward(sim, get_tasks("train")[0]) == 0.0      # replayed, not an exception
    # the same record claimed for another task earns nothing
    assert ts.score([line.replace(f'"case": "{seed}"', '"case": "1001"')], ["1001"])["solved"] == 0


def test_the_scorer_and_the_run_use_the_same_judges(monkeypatch):
    import tau2.evaluator.evaluator_nl_assertions as nl
    from cascode.envs.tau2_retail import configure_judges
    for v in (None, "nvidia_nim/moonshotai/kimi-k3.1-pro"):
        if v is None:
            monkeypatch.delenv("CASCODE_TAU2_JUDGE", raising=False)
        else:
            monkeypatch.setenv("CASCODE_TAU2_JUDGE", v)
        a = configure_judges()
        run_nl = (nl.DEFAULT_LLM_NL_ASSERTIONS, dict(nl.DEFAULT_LLM_NL_ASSERTIONS_ARGS))
        assert ts.configure_judges() == a and (nl.DEFAULT_LLM_NL_ASSERTIONS, nl.DEFAULT_LLM_NL_ASSERTIONS_ARGS) == run_nl
        assert "gpt" not in a.model_dump_json() and "gpt" not in run_nl[0]
