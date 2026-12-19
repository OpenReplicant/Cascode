defmodule Cascode.HTTPTemplateTest do
  use ExUnit.Case, async: false
  import Cascode.TestHelpers
  alias Cascode.Proxy.Templates.{HTTP, ModelProvider}

  # a one-route HTTP server on 127.0.0.1: answers 200 on `ok_path`, 503 elsewhere; offline
  defp serve(ok_path) do
    {:ok, l} = :gen_tcp.listen(0, [:binary, active: false, reuseaddr: true, ip: {127, 0, 0, 1}])
    {:ok, port} = :inet.port(l)
    test = self()

    spawn_link(fn -> accept(l, ok_path, test) end)
    "http://127.0.0.1:#{port}"
  end

  defp accept(l, ok_path, test) do
    {:ok, s} = :gen_tcp.accept(l)
    {:ok, req} = :gen_tcp.recv(s, 0)
    [_method, path | _] = String.split(req, " ", parts: 3)
    send(test, {:path, path})
    {code, body} = if path == ok_path, do: {"200 OK", "fine"}, else: {"503 Service Unavailable", "no"}
    :gen_tcp.send(s, "HTTP/1.1 #{code}\r\ncontent-length: #{byte_size(body)}\r\nconnection: close\r\n\r\n#{body}")
    :gen_tcp.close(s)
    accept(l, ok_path, test)
  end

  test "probes the health path and forwards requests" do
    url = serve("/health")
    {:ok, conn} = HTTP.connect(%{url: url <> "/"})
    assert :ok = HTTP.probe(conn)
    assert {:ok, %{status: 503, body: "no"}} = HTTP.forward(conn, %{method: :post, path: "/x", body: "{}"})
    assert {:error, {:status, 503}} = HTTP.probe(%{conn | health_path: "/other"})
  end

  test "a model provider is probed at /v1/models" do
    url = serve("/v1/models")
    {:ok, conn} = ModelProvider.connect(%{url: url})
    assert :ok = ModelProvider.probe(conn)
    assert_received {:path, "/v1/models"}
  end

  test "a health-check proxy over HTTP marks a closed port down" do
    {:ok, l} = :gen_tcp.listen(0, ip: {127, 0, 0, 1})
    {:ok, port} = :inet.port(l)
    :gen_tcp.close(l)
    n = {:proxy, :closed_port}

    spec = %{
      intent: "x",
      kpis: %{},
      role: :health_check,
      fail_after: 1,
      probe_every_ms: 20,
      endpoint: %{url: "http://127.0.0.1:#{port}"}
    }

    {:ok, _} = Cascode.Proxy.start(n, HTTP, spec)
    eventually(fn -> Cascode.Proxy.status(n).status == :down end)
    Cascode.Placement.stop(n)
  end

  test "an endpoint without a usable URL is refused at connect" do
    assert {:error, {:bad_url, "ftp://x"}} = HTTP.connect(%{url: "ftp://x"})
    assert {:error, {:no_url, %{}}} = HTTP.connect(%{})
  end
end
