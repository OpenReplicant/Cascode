"""Every test runs offline: any socket connect or DNS lookup raises, and no API key is visible."""
import os
import socket
import sys
from pathlib import Path

import pytest

sys.path.insert(0, str(Path(__file__).parent))


class SocketBlocked(RuntimeError):
    pass


def _blocked(*a, **k):
    raise SocketBlocked("network access is blocked in tests")


@pytest.fixture(autouse=True)
def _offline(monkeypatch):
    for name in ("connect", "connect_ex"):
        monkeypatch.setattr(socket.socket, name, _blocked)
    monkeypatch.setattr(socket, "create_connection", _blocked)
    monkeypatch.setattr(socket, "getaddrinfo", _blocked)
    for key in ("OPENROUTER_API_KEY", "TYPESAFE_API_KEY"):
        monkeypatch.delenv(key, raising=False)
    yield


# Tests over 1 s, marked `slow` in one place: `pytest -m "not slow"` is the quick check (about 20 s, against about 2 min).
SLOW = {
    "test_m3_trust.py": None,                       # its fixtures label and calibrate 100 traces
    "test_babyai_skill.py": {"test_s2_only_is_not_capped_by_the_handoff_budget",
                             "test_skill_is_fresh_and_passes_every_contract_test"},
    "test_m4_experiment.py": {"test_epsilon_sweep_calibrates_each_point_from_dev_labels",
                              "test_offline_grid_writes_a_complete_report"},
    "test_live_bindings_offline.py": {"test_s2_only_with_the_oracle_succeeds_on_all_100_seeds"},
    "test_babyai_env.py": {"test_oracle_plan_earns_reward_through_the_controller",
                           "test_labeler_skips_refused_steps_in_the_replay",
                           "test_labeler_marks_the_oracle_plan_optimal_and_detours_wrong"},
    "test_seeded_order_desk.py": {"test_oracle_reaches_goal_met_on_every_solvable_seed"},
}


def pytest_configure(config):
    config.addinivalue_line("markers", "slow: over about 1 s; skip with -m 'not slow'")


def pytest_collection_modifyitems(config, items):
    for item in items:
        names = SLOW.get(item.path.name, ())
        if names is None or item.originalname in names:
            item.add_marker(pytest.mark.slow)
