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
