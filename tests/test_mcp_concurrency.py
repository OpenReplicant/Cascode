"""The MCP server under concurrent tool calls (analysis 2026-12-12 §4.2.12)."""
from cascode.core import RecordedDecider
from cascode.mcp_server import Harness, _write_skill

from test_mcp_server import ACTIONS, policy


def test_refit_swapping_the_service_does_not_close_it_under_a_running_decide(tmp_path):
    """Analysis 2026-12-12 §4.2.12: the SDK runs sync tools on worker threads, and refit's fresh service closed the old
    one (and its observer process) while a decide on another thread was still using it."""
    import threading
    started, release = threading.Event(), threading.Event()
    answer = policy("billing", 0.95)

    def slow(state, questions):
        started.set()
        release.wait(10)
        return answer(state, questions)
    h = Harness(tmp_path / "skills", tmp_path / "state")
    h._models = (RecordedDecider(slow), "B1", None, "recorded/test")
    _write_skill(h.skills, "ticket-routing", "Route a support ticket.", "Pick the team.", ACTIONS)
    old = h.service("ticket-routing")
    out = {}
    t = threading.Thread(target=lambda: out.update(r=h.decide("ticket-routing", "Charged twice.",
                                                              options=["billing", "tech"], episode_id="t9")))
    try:
        t.start()
        assert started.wait(10)                            # the decision is inside System 1 now
        new = h.service("ticket-routing", fresh=True)      # what refit does
        assert new is not old and old._observer._proc is not None     # still open: decide is using it
    finally:
        release.set()
        t.join(10)
    assert out["r"]["status"] == "decided" and out["r"]["action"] == "route"
    assert old._observer._proc is None and not h._retired and not h._users       # closed by the last user
    h.close()
