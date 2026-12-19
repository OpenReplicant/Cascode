defmodule Cascode.ProxyTest do
  use ExUnit.Case, async: false
  import Cascode.TestHelpers
  alias Cascode.{Placement, Proxy, TestRemote}

  defp name, do: {:proxy, System.unique_integer([:positive])}

  defp spec(remote, extra) do
    Map.merge(%{intent: "a component off the BEAM", kpis: %{}, endpoint: %{remote: remote}, probe_every_ms: 20}, extra)
  end

  test "an observer keeps the component's last reported state" do
    {:ok, r} = TestRemote.start()
    n = name()
    {:ok, _} = Proxy.start(n, Cascode.TestTemplate, spec(r, %{}))
    assert %{role: :observer, status: :unknown, connected: true} = Proxy.status(n)
    Proxy.report(n, %{"queue" => 3})
    Proxy.report(n, %{"load" => 0.5})

    assert %{status: :up, last: %{"queue" => 3, "load" => 0.5}} =
             eventually(fn -> (s = Proxy.status(n)).status == :up && s end)

    assert {:error, :not_a_gateway} = Proxy.call(n, :anything)
  end

  test "a health check marks the component down after failed probes and up again when it recovers" do
    {:ok, r} = TestRemote.start()
    n = name()
    {:ok, _} = Proxy.start(n, Cascode.TestTemplate, spec(r, %{role: :health_check, fail_after: 2}))
    eventually(fn -> Proxy.status(n).status == :up end)
    TestRemote.set_healthy(r, false)
    eventually(fn -> Proxy.status(n).status == :down end)
    TestRemote.set_healthy(r, true)
    eventually(fn -> Proxy.status(n).status == :up end)
  end

  test "a gateway passes calls through, within its limit, and can cut and restore traffic" do
    {:ok, r} = TestRemote.start()
    n = name()
    {:ok, _} = Proxy.start(n, Cascode.TestTemplate, spec(r, %{role: :gateway, limit: {2, 60_000}}))
    assert {:ok, {:forwarded, 1}} = Proxy.call(n, 1)
    assert :ok = Proxy.cut(n)
    assert {:error, :cut} = Proxy.call(n, 2)
    assert :ok = Proxy.restore(n)
    assert {:ok, {:forwarded, 3}} = Proxy.call(n, 3)
    assert {:error, :limited} = Proxy.call(n, 4)
  end

  test "a proxy's restart reconnects and never restarts the remote" do
    {:ok, r} = TestRemote.start()
    n = name()
    {:ok, old} = Proxy.start(n, Cascode.TestTemplate, spec(r, %{role: :health_check}))
    assert TestRemote.connects(r) == 1
    Process.exit(old, :kill)
    eventually(fn -> (p = Placement.whereis(n)) && p != old end)
    assert TestRemote.connects(r) == 2
    assert Process.alive?(r)
  end

  test "a bad role is refused" do
    {:ok, r} = TestRemote.start()
    assert {:error, {:bad_role, :owner}} = Proxy.start(name(), Cascode.TestTemplate, spec(r, %{role: :owner}))
  end
end
