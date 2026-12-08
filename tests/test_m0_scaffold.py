"""M0: the suite is offline."""
import socket

import pytest

from conftest import SocketBlocked


def test_any_socket_connect_raises():
    s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    try:
        with pytest.raises(SocketBlocked):
            s.connect(("127.0.0.1", 9))
    finally:
        s.close()
    with pytest.raises(SocketBlocked):
        socket.create_connection(("example.com", 443))
