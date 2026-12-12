"""Cascode's client for environments served by another process (cascode/envs/remote.py, contracts §1.4). Offline: MCP
in process and over stdio (a child process, no sockets), HTTP through a mock transport."""
import json
import sys
from pathlib import Path

import pytest

pytest.importorskip("mcp")

from cascode.contracts.models import EnvExecuteRequest, EnvObserveRequest  # noqa: E402
from cascode.core import ActionSpace, RecordedDecider  # noqa: E402
from cascode.envs.remote import EnvWireError, HttpEnvironment, McpEnvironment, connect  # noqa: E402
from cascode.experiment.policies import plan_policy  # noqa: E402
from cascode.loop.controller import EpisodeInfo, PairController  # noqa: E402

import remote_env_server  # noqa: E402

GOAL = "Find out what the person wants for lunch, and note it"
PLAN = [("note", {"words": "The person wants soup."})]


def run_episode(env):
    space = ActionSpace.from_dict({"actions": env.actions(), "confirm": {"via": "none"}})
    return PairController(space, env, RecordedDecider(plan_policy(PLAN))).run(GOAL, EpisodeInfo("r", "remote", seed=0))


def test_a_whole_episode_over_mcp_in_process():
    board = remote_env_server.Board()
    with McpEnvironment(remote_env_server.server(board), message="lunch") as env:
        res = run_episode(env)
    assert board.goal == GOAL                       # reset reached the server
    assert board.notes == ["The person wants soup."]
    assert [s.action for s in res.run.steps if s.verdict == "run"] == ["note"]
    assert res.run.steps[-1].verdict == "finish"
    assert set(board.messages) == {"lunch"}         # the message goes with every observe


def test_a_whole_episode_over_stdio():
    server = str(Path(__file__).parent / "remote_env_server.py")
    with McpEnvironment.stdio(sys.executable, [server]) as env:
        res = run_episode(env)
    assert [s.action for s in res.run.steps if s.verdict == "run"] == ["note"]
    assert res.run.steps[-1].verdict == "finish"


def test_a_server_without_reset_or_actions_tools_still_serves():
    board = remote_env_server.Board()
    with McpEnvironment(remote_env_server.server(board, bare=True)) as env:
        env.reset(GOAL)                              # nothing to call: the server holds its own goal
        assert board.goal is None
        assert env.actions() == remote_env_server.ACTIONS   # read from the observation's fields
        assert env.raw()["fields"]["see"] == 1


def test_a_refused_action_is_a_result_not_an_exception():
    with McpEnvironment(remote_env_server.server()) as env:
        r = env.execute("delete", {})
    assert r.ok is False and "delete" in r.text


def test_a_server_without_observe_and_execute_is_refused():
    from mcp.server import MCPServer
    mcp = MCPServer("not-an-env")

    @mcp.tool()
    def observe() -> str:
        return "{}"

    with pytest.raises(EnvWireError, match="execute"):
        McpEnvironment(mcp)


def test_an_answer_outside_the_contract_raises():
    from mcp.server import MCPServer
    mcp = MCPServer("bad-env")

    @mcp.tool()
    def observe(message: str = "") -> str:
        return json.dumps({"text": "hi", "reward": 1})       # an unknown key, and a hidden one

    @mcp.tool()
    def execute(action: str, params: dict | None = None) -> str:
        return "done"

    with McpEnvironment(mcp) as env:
        with pytest.raises(EnvWireError, match="observation"):
            env.observe()
        with pytest.raises(EnvWireError, match="JSON"):
            env.execute("x", {})


# ---------------------------------------------------------------- HTTP

def http_board(board, seen):
    import httpx

    def handle(request):
        seen.append(request)
        op = request.url.path.rsplit("/", 1)[-1]
        if request.headers.get("authorization") != "Bearer k1":
            return httpx.Response(401, text="no key")
        body = json.loads(request.content or b"{}")
        if op == "observe":
            EnvObserveRequest.model_validate(body)
            return httpx.Response(200, json=board.observe(body.get("message", "")))
        if op == "execute":
            EnvExecuteRequest.model_validate(body)
            try:
                return httpx.Response(200, json=board.execute(body["action"], body["params"]))
            except Exception as e:
                return httpx.Response(400, text=str(e))
        if op == "reset":
            board.goal = body.get("goal")
            return httpx.Response(200, json={"ok": True})
        if op == "actions":
            return httpx.Response(200, json={"actions": remote_env_server.ACTIONS})
        return httpx.Response(500, text="boom")

    return httpx.Client(transport=httpx.MockTransport(handle))


BASE = "http://127.0.0.1:8765/c/memory/v1/env"


def test_a_whole_episode_over_http_with_a_key():
    pytest.importorskip("httpx")
    board, seen = remote_env_server.Board(), []
    env = HttpEnvironment(BASE + "/", token="k1", offers=("reset", "actions"), client=http_board(board, seen))
    res = run_episode(env)
    assert board.goal == GOAL and board.notes == ["The person wants soup."]
    assert res.run.steps[-1].verdict == "finish"
    assert {r.url.path for r in seen} >= {"/c/memory/v1/env/observe", "/c/memory/v1/env/execute"}


def test_http_refusals_and_failures():
    pytest.importorskip("httpx")
    board, seen = remote_env_server.Board(), []
    env = HttpEnvironment(BASE, token="k1", client=http_board(board, seen))
    env.reset(GOAL)                                  # not offered: nothing is sent
    assert board.goal is None and not seen
    r = env.execute("delete", {})
    assert r.ok is False and "delete" in r.text      # a 400 is the environment's refusal
    with pytest.raises(EnvWireError, match="401"):
        HttpEnvironment(BASE, token="wrong", client=http_board(board, [])).observe()
    with pytest.raises(ValueError):
        HttpEnvironment(BASE, offers=("delete",), client=http_board(board, []))


def test_connect_picks_the_wire():
    pytest.importorskip("httpx")
    assert isinstance(connect(BASE), HttpEnvironment)
    with pytest.raises(ValueError):
        connect([])
