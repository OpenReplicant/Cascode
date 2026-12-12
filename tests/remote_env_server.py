"""A small environment served over MCP, shaped like graphboard's board (boardenv.py): tools `observe(message)` and
`execute(action, params)` answering JSON text, plus `reset(goal)` and `actions()`. Used in process by
test_env_remote.py, and as a stdio server: `python remote_env_server.py [--bare]` (--bare: observe and execute only)."""
import json
import sys

from mcp.server import MCPServer
from mcp.server.mcpserver.exceptions import ToolError

WORDS = ["The person wants soup.", "Nothing is known yet."]
ACTIONS = {"note": {"description": "Keep these words as a note", "risk": "write",
                    "params": {"words": {"from": "words", "instructions": "The words the goal asks to note"}}},
           "ask": {"description": "Ask the person a question", "risk": "read",
                   "params": {"question": {"from": "questions"}}}}


class Board:
    def __init__(self):
        self.goal, self.notes, self.seen, self.messages = None, [], 0, []

    def observe(self, message=""):
        self.seen += 1
        self.messages.append(message)
        text = "\n".join([f"Goal: {self.goal or 'none'}", *(f"Noted: {n}" for n in self.notes)])
        return {"text": text, "fields": {"see": self.seen, "actions": ACTIONS},
                "candidates": {"words": WORDS, "questions": ["What should I note?"]}, "terminal": False}

    def execute(self, action, params):
        if action == "finish":
            return {"ok": True, "text": "finished", "fields": {}, "terminal": True}
        if action == "note":
            self.notes.append(params["words"])
            return {"ok": True, "text": "noted", "fields": {"cause": self.seen}, "terminal": False}
        if action == "ask":
            return {"ok": True, "text": "asked", "fields": {}, "terminal": False}
        raise ToolError(f"no action {action!r}")


def server(board=None, bare=False):
    board = board or Board()
    mcp = MCPServer("remote-env-test")

    @mcp.tool()
    def observe(message: str = "") -> str:
        return json.dumps(board.observe(message))

    @mcp.tool()
    def execute(action: str, params: dict | None = None) -> str:
        return json.dumps(board.execute(action, params or {}))

    if not bare:
        @mcp.tool()
        def reset(goal: str | None = None) -> str:
            board.goal, board.notes = goal, []
            return json.dumps({"ok": True})

        @mcp.tool()
        def actions() -> str:
            return json.dumps(ACTIONS)

    return mcp


if __name__ == "__main__":
    server(bare="--bare" in sys.argv[1:]).run()
