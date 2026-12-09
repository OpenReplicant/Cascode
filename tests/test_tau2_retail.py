"""τ² retail (s1-specs/tau2-retail.md), offline: the customer is litellm's mock (no network), System 2 the oracle."""
import json
from pathlib import Path

import pytest

pytest.importorskip("tau2")

from cascode.envs.tau2_retail import Tau2Retail, gold_actions, harvest, task_for_seed, tool_call  # noqa: E402
from cascode.evaluator.tau2_labeler import Tau2Labeler  # noqa: E402
from cascode.experiment.runner import run_arm  # noqa: E402
from cascode.skill.loader import load  # noqa: E402

SKILL = Path(__file__).resolve().parents[1] / "skills" / "tau2-retail"
MOCK = "Hi, I need help with order #W2378156."


@pytest.fixture
def mock_customer(monkeypatch):
    monkeypatch.setenv("CASCODE_TAU2_USER_MOCK", MOCK)


def test_seeds_split_train_and_test():
    assert task_for_seed(1000)[0] == "train" and task_for_seed(0)[0] == "test"
    assert task_for_seed(1000)[1].id == task_for_seed(1074)[1].id and task_for_seed(1074)[2] == 1


def test_harvest_finds_ids_by_kind():
    text = ('user: my order is #W2378156, email a.b@x.com\ntool: {"user_id": "yusuf_rossi_9620", "items": '
            '[{"product_id": "1656367028", "item_id": "1151293680"}], "payment_method_id": "credit_card_9513926"}')
    h = harvest(text)
    assert h["order_id"] == ["#W2378156"] and h["email"] == ["a.b@x.com"] and h["user_id"] == ["yusuf_rossi_9620"]
    assert h["product_id"] == ["1656367028"] and h["item_id"] == ["1151293680"]
    assert h["payment_method_id"] == ["credit_card_9513926"]


def test_tool_calls_parse_lists_written_as_text():
    call = json.loads(tool_call("return_delivered_order_items",
                                {"order_id": "#W1", "item_ids": '["1", "2"]', "payment_method_id": "paypal_1234567"}))
    assert call["arguments"]["item_ids"] == ["1", "2"]
    assert tool_call("respond", {"text": "Hello"}) == "Hello"


def test_the_decision_path_never_sees_the_task(mock_customer):
    env = Tau2Retail(1000)
    env.reset()
    raw = json.dumps(env.raw())
    scenario = task_for_seed(1000)[1].user_scenario.instructions
    assert scenario.reason_for_call[:40] not in raw and "evaluation_criteria" not in raw


def test_labels_writes_against_gold():
    gold = gold_actions(1000)
    name, args = next((n, a) for n, a in gold if n == "exchange_delivered_order_items")
    steps = [{"action": "respond", "params": {"text": None}, "verdict": "refused"},
             {"action": "get_order_details", "params": {"order_id": args["order_id"]}, "verdict": "run"},
             {"action": "get_order_details", "params": {"order_id": "#W0000000"}, "verdict": "run"},
             {"action": name, "params": {"order_id": args["order_id"], "item_ids": None}, "verdict": "refused"},
             {"action": "cancel_pending_order", "params": {"order_id": args["order_id"]}, "verdict": "refused"},
             {"action": name, "params": dict(args), "verdict": "run", "actor": "s2", "result": {"ok": True}},
             {"action": name, "params": dict(args), "verdict": "run", "actor": "s2", "result": {"ok": True}}]
    labels = [x.label for x in Tau2Labeler().label_trace({"run_id": "r", "episode": {"seed": 1000}, "steps": steps})]
    assert labels == ["unknown", "optimal", "acceptable", "optimal", "wrong", "optimal", "wrong"]


@pytest.mark.slow
def test_the_pair_runs_offline_and_system_2_writes_the_exchange(tmp_path, mock_customer):
    s = run_arm("pair_step", [1000], tmp_path / "pair", skill_dir=SKILL, policy="perfect")
    trace = json.loads(next((tmp_path / "pair" / "traces").glob("*.json")).read_text())
    by = [(st["action"], st.get("actor"), st["verdict"]) for st in trace["steps"]]
    assert ("find_user_id_by_name_zip", "s1", "refused") == by[0]           # names are System 2's to write
    assert ("get_order_details", "s1", "run") in by                         # a read System 1 may run
    assert any(a == "exchange_delivered_order_items" and actor == "s2" for a, actor, _ in by)
    assert {h["reason"] for h in trace["handoffs"]} >= {"s2_writes"}
    assert not load(SKILL).stale and s["episodes"] == 1


def test_a_repeated_lookup_is_refused_until_the_customer_speaks(mock_customer):
    env = Tau2Retail(1000)
    env.reset()
    assert env.execute("get_order_details", {"order_id": "#W2378156"}).ok
    again = env.execute("get_order_details", {"order_id": "#W2378156"})
    assert not again.ok and "already called" in again.text and "already called" in env.raw()["text"]
    env.execute("respond", {"text": "Which items?"})                      # the customer answers
    assert env.execute("get_order_details", {"order_id": "#W2378156"}).ok
