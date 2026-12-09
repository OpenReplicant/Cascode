"""System 2 direct while System 1 uses a gateway (CASCODE_S2_DIRECT=1): no gateway URL, no gateway key to the provider."""
from cascode.models import make_s2


def test_direct_skips_the_gateway(monkeypatch):
    monkeypatch.setenv("CASCODE_GATEWAY_URL", "http://127.0.0.1:8090")
    monkeypatch.setenv("CASCODE_GATEWAY_KEY", "vk-test")
    monkeypatch.setenv("NVIDIA_API_KEY", "nv-test")
    via = make_s2("nim/nvidia/x")
    assert via._chat.url.startswith("http://127.0.0.1:8090") and via._chat.headers.get("x-bf-vk") == "vk-test"
    monkeypatch.setenv("CASCODE_S2_DIRECT", "1")
    direct = make_s2("nim/nvidia/x")
    assert direct._chat.url.startswith("https://integrate.api.nvidia.com") and "x-bf-vk" not in direct._chat.headers
