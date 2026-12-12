"""Environments served by another process: Cascode's client for the remote environment wire (contracts §1.4).

A graphboard board, a world in a container, anything that serves `observe` and `execute` over MCP or HTTP, driven by
the same loop as an in-process environment (`core/env.py`). The wire is the c0 models `EnvObserveRequest`,
`Observation`, `EnvExecuteRequest` and `EnvResult` (schemas/c0); both sides test against those files.

    McpEnvironment(server)      MCP tools `observe(message)` and `execute(action, params)`; optional `reset(goal)` and
                                `actions()`. SERVER is what `mcp.client.Client` takes: a URL (Streamable HTTP), an
                                `mcp.client.stdio.StdioServerParameters` (see `McpEnvironment.stdio`), or an in-process
                                server. A tool may answer JSON text (graphboard does) or structured content.
    HttpEnvironment(base_url)   POST BASE/observe and BASE/execute with the c0 bodies; POST BASE/reset and
                                GET BASE/actions only when the server is said to offer them (OFFERS), since plain HTTP
                                cannot list what a server has. graphboard's BASE is http://HOST:PORT/c/<board>/v1/env.
    connect(target)             one of the two from a string or a command list.

Who acts is the connection's, never a request's: graphboard fixes the actor with `--actor` on the server's command
line (stdio) and, over HTTP, will bind it to a per-actor key; pass that key as TOKEN (sent as a bearer token). Nothing
here can name an actor, so a decision cannot claim to be someone else's.

A refusal is an outcome: a tool error or a 4xx on `execute` comes back as `Result(ok=False)` with the reason, so the
loop sees why. Anything else that breaks the wire (a missing tool, a body that is not the contract, a 5xx, a failed
`observe`) raises `EnvWireError`.
"""
from __future__ import annotations

import functools
import json
from typing import Any

from pydantic import ValidationError

from ..contracts.models import EnvExecuteRequest, EnvObserveRequest, EnvResult
from ..contracts.models import Observation as WireObservation
from ..core.env import Environment, Observation, Result


class EnvWireError(RuntimeError):
    """The remote environment broke the wire contract or could not be reached."""


def _observation(d: Any, where: str) -> Observation:
    try:
        m = WireObservation.model_validate(d)
    except ValidationError as e:
        raise EnvWireError(f"{where}: not an observation (contracts §1.4): {e}") from None
    return Observation(text=m.text, fields=m.fields, candidates=m.candidates, terminal=m.terminal,
                       artifacts=m.artifacts, realtime=m.realtime)


def _result(d: Any, where: str) -> Result:
    try:
        m = EnvResult.model_validate(d)
    except ValidationError as e:
        raise EnvWireError(f"{where}: not a result (contracts §1.4): {e}") from None
    return Result(ok=m.ok, text=m.text, fields=m.fields, artifacts=m.artifacts, terminal=m.terminal)


class _Remote(Environment):
    """What both clients share: the last raw observation (for an observer), the message, the action declarations."""

    def __init__(self, message: str = ""):
        self.message = message
        self._raw: dict | None = None

    # the transport: each returns the decoded body, or None for an optional operation the server does not offer
    def _observe(self, body: dict) -> Any: raise NotImplementedError
    def _execute(self, body: dict) -> tuple[bool, Any]: raise NotImplementedError    # (refused, body or reason)
    def _reset(self, goal: str | None) -> None: raise NotImplementedError
    def _actions(self) -> Any: raise NotImplementedError

    def raw(self) -> dict:
        """The last observation as the server sent it (a skill's observer reads this); observes first if none yet."""
        if self._raw is None:
            self.observe()
        return self._raw

    def observe(self) -> Observation:
        body = EnvObserveRequest(message=self.message).model_dump()
        d = self._observe(body)
        obs = _observation(d, "observe")
        self._raw = d
        return obs

    def execute(self, action: str, params: dict) -> Result:
        body = EnvExecuteRequest(action=action, params=dict(params or {})).model_dump()
        refused, d = self._execute(body)
        if refused:
            return Result(ok=False, text=str(d))
        return _result(d, f"execute {action!r}")

    def reset(self, goal: str | None = None) -> None:
        """Start an episode where the server offers `reset`; else the server holds its own goal (a board does)."""
        self._raw = None
        self._reset(goal)

    def actions(self) -> dict | None:
        """The action declarations the environment offers, in `core/actions.py`'s format (for `ActionSpace.from_dict`):
        from the server's `actions` operation if it has one, else the `actions` field of an observation, else None."""
        d = self._actions()
        if d is None:
            d = (self.raw().get("fields") or {}).get("actions")
        if isinstance(d, dict) and isinstance(d.get("actions"), dict):
            d = d["actions"]
        if d is not None and not isinstance(d, dict):
            raise EnvWireError(f"actions: expected a mapping of declarations, got {type(d).__name__}")
        return d


def _decoded(result, where: str) -> Any:
    """A tool's answer as data: JSON text content first (graphboard answers a JSON string), else structured content."""
    texts = [c.text for c in result.content or [] if getattr(c, "type", None) == "text"]
    text = "\n".join(texts)
    try:
        return json.loads(text)
    except (TypeError, ValueError):
        pass
    sc = result.structured_content
    if isinstance(sc, dict):
        if set(sc) == {"result"}:              # a tool returning a plain value is wrapped as {"result": value}
            sc = sc["result"]
            if isinstance(sc, str):
                try:
                    return json.loads(sc)
                except ValueError:
                    raise EnvWireError(f"{where}: the tool answered no JSON: {sc[:300]!r}") from None
        return sc
    raise EnvWireError(f"{where}: the tool answered no JSON: {text[:300]!r}")


def _error_text(result) -> str:
    return "\n".join(getattr(c, "text", "") for c in result.content or []).strip() or "the tool reported an error"


class McpEnvironment(_Remote):
    """An environment served as MCP tools. Synchronous, as the loop is: the MCP session runs on its own event loop in a
    background thread for the life of this object, so call `close()` (or use it as a context manager)."""

    TOOLS = {"observe": "observe", "execute": "execute", "reset": "reset", "actions": "actions"}

    def __init__(self, server, *, message: str = "", tools: dict | None = None, timeout: float | None = 60.0):
        super().__init__(message)
        from anyio.from_thread import start_blocking_portal
        from mcp.client import Client

        self.tools = {**self.TOOLS, **(tools or {})}
        self._portal_cm = start_blocking_portal()
        self._portal = self._portal_cm.__enter__()
        self._client_cm = None
        try:
            self._client_cm = self._portal.wrap_async_context_manager(Client(server, read_timeout_seconds=timeout))
            self._client = self._client_cm.__enter__()
            listed = self._portal.call(self._client.list_tools)
            self.offered = {t.name for t in listed.tools}
            missing = [self.tools[k] for k in ("observe", "execute") if self.tools[k] not in self.offered]
            if missing:
                raise EnvWireError(f"the server offers no {' or '.join(missing)} tool; it has {sorted(self.offered)}")
        except BaseException:
            self.close()
            raise

    @classmethod
    def stdio(cls, command: str, args: list[str] | None = None, *, env: dict | None = None, cwd: str | None = None,
              **kw) -> "McpEnvironment":
        """A server started as a child process speaking MCP on stdio, e.g. graphboard's
        `mcp_server.py FOLDER --actor NAME`."""
        from mcp.client.stdio import StdioServerParameters
        return cls(StdioServerParameters(command=command, args=list(args or []), env=env, cwd=cwd), **kw)

    def _call(self, op: str, arguments: dict):
        name = self.tools[op]
        try:
            return self._portal.call(functools.partial(self._client.call_tool, name, arguments))
        except Exception as e:      # the session or transport failed: the wire, not the action
            raise EnvWireError(f"{name}: {type(e).__name__}: {e}") from e

    def _observe(self, body):
        r = self._call("observe", body)
        if r.is_error:
            raise EnvWireError(f"observe: {_error_text(r)}")
        return _decoded(r, "observe")

    def _execute(self, body):
        r = self._call("execute", body)
        if r.is_error:
            return True, _error_text(r)
        return False, _decoded(r, "execute")

    def _reset(self, goal):
        if self.tools["reset"] in self.offered:
            r = self._call("reset", {"goal": goal} if goal is not None else {})
            if r.is_error:
                raise EnvWireError(f"reset: {_error_text(r)}")

    def _actions(self):
        if self.tools["actions"] not in self.offered:
            return None
        r = self._call("actions", {})
        if r.is_error:
            raise EnvWireError(f"actions: {_error_text(r)}")
        return _decoded(r, "actions")

    def close(self) -> None:
        cm, self._client_cm = getattr(self, "_client_cm", None), None
        try:
            if cm is not None:
                cm.__exit__(None, None, None)
        finally:
            pcm, self._portal_cm = getattr(self, "_portal_cm", None), None
            if pcm is not None:
                pcm.__exit__(None, None, None)

    def __enter__(self):
        return self

    def __exit__(self, *exc):
        self.close()


class HttpEnvironment(_Remote):
    """An environment served over plain HTTP at BASE_URL (graphboard: http://HOST:PORT/c/<board>/v1/env). TOKEN, if
    given, goes as `Authorization: Bearer`. OFFERS: which of `reset` and `actions` the server serves (graphboard
    serves neither today). CLIENT: an `httpx.Client` to use instead of a new one (tests pass one with a mock
    transport)."""

    def __init__(self, base_url: str, *, token: str | None = None, message: str = "", timeout: float = 60.0,
                 offers: tuple = (), client=None):
        super().__init__(message)
        unknown = set(offers) - {"reset", "actions"}
        if unknown:
            raise ValueError(f"offers: unknown operations {sorted(unknown)}; there is reset and actions")
        self.offers = frozenset(offers)
        import httpx
        self.base = base_url.rstrip("/")
        self._own = client is None
        self._http = client if client is not None else httpx.Client(timeout=timeout)
        self._headers = {"Authorization": f"Bearer {token}"} if token else {}

    def _send(self, method: str, op: str, body: dict | None = None):
        import httpx
        try:
            return self._http.request(method, f"{self.base}/{op}", json=body, headers=self._headers)
        except httpx.HTTPError as e:
            raise EnvWireError(f"{op}: {type(e).__name__}: {e}") from e

    @staticmethod
    def _json(r, op: str):
        try:
            return r.json()
        except ValueError:
            raise EnvWireError(f"{op}: HTTP {r.status_code}, not JSON: {r.text[:300]!r}") from None

    def _observe(self, body):
        r = self._send("POST", "observe", body)
        if r.status_code != 200:
            raise EnvWireError(f"observe: HTTP {r.status_code}: {r.text[:300]}")
        return self._json(r, "observe")

    def _execute(self, body):
        r = self._send("POST", "execute", body)
        if 400 <= r.status_code < 500 and r.status_code not in (401, 403, 404):
            return True, r.text.strip() or f"HTTP {r.status_code}"
        if r.status_code != 200:
            raise EnvWireError(f"execute: HTTP {r.status_code}: {r.text[:300]}")
        return False, self._json(r, "execute")

    def _reset(self, goal):
        if "reset" not in self.offers:
            return
        r = self._send("POST", "reset", {"goal": goal} if goal is not None else {})
        if r.status_code != 200:
            raise EnvWireError(f"reset: HTTP {r.status_code}: {r.text[:300]}")

    def _actions(self):
        if "actions" not in self.offers:
            return None
        r = self._send("GET", "actions")
        if r.status_code != 200:
            raise EnvWireError(f"actions: HTTP {r.status_code}: {r.text[:300]}")
        return self._json(r, "actions")

    def close(self) -> None:
        if self._own:
            self._http.close()

    def __enter__(self):
        return self

    def __exit__(self, *exc):
        self.close()


def connect(target, **kw) -> _Remote:
    """A remote environment from TARGET: an http(s) URL whose path ends in `/v1/env` is the plain HTTP wire; any other
    http(s) URL is an MCP server (Streamable HTTP); a list of strings, or a string with spaces, is a command started as
    an MCP server on stdio."""
    if isinstance(target, str) and target.startswith(("http://", "https://")):
        if target.rstrip("/").endswith("/v1/env"):
            return HttpEnvironment(target, **kw)
        return McpEnvironment(target, **kw)
    parts = target.split() if isinstance(target, str) else list(target)
    if not parts:
        raise ValueError("connect: an empty command")
    return McpEnvironment.stdio(parts[0], parts[1:], **kw)


__all__ = ["EnvWireError", "McpEnvironment", "HttpEnvironment", "connect"]
