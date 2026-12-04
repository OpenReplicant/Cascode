"""M0: offline suite, pinned upstream, upstream Controller smoke test."""
import socket

import pytest

from conftest import SocketBlocked
from upstream_policy import perfect


def test_any_socket_connect_raises():
    s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    try:
        with pytest.raises(SocketBlocked):
            s.connect(("127.0.0.1", 9))
    finally:
        s.close()
    with pytest.raises(SocketBlocked):
        socket.create_connection(("example.com", 443))


def test_upstream_is_the_pinned_release():
    systemone_harness = pytest.importorskip("systemone_harness")   # reference only (modules.md §0)
    assert systemone_harness.__version__ == "0.4.0"   # e45a20d ships 0.4.0


def test_upstream_controller_reaches_environment_terminal_on_ship_cheapest():
    up = pytest.importorskip("systemone_harness")
    Controller, RecordedProvider, OrderWorkflow = up.Controller, up.RecordedProvider, up.envs.OrderWorkflow
    env = OrderWorkflow("ship_cheapest")
    run = Controller(OrderWorkflow.action_space(), env, RecordedProvider(perfect)).run(env.goal)
    assert run.status == "completed" and run.reason == "environment_terminal"
    assert env.goal_met()


def test_upstream_installed_from_commit_e45a20d():
    pytest.importorskip("systemone_harness")
    import json
    from importlib.metadata import distribution
    direct = json.loads(distribution("systemone-harness").read_text("direct_url.json") or "{}")
    assert direct.get("vcs_info", {}).get("commit_id", "").startswith("e45a20d")
