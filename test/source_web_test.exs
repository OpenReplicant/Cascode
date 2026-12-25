defmodule Cascode.SourceWebTest do
  use ExUnit.Case, async: true
  alias Cascode.{HTTP, Ledger, Session}
  alias Cascode.Source.Web

  @moduletag :tmp_dir

  # a service that answers as the agent says
  defp service(answer) do
    {:ok, agent} = Agent.start_link(fn -> answer end)
    test = self()

    {_, port} =
      HTTP.serve(fn r, socket ->
        send(test, {:asked, r.path})

        case Agent.get(agent, & &1) do
          fun when is_function(fun) -> fun.(r, socket)
          {status, headers, body} -> HTTP.respond(socket, status, headers, body)
        end
      end)

    {agent, "http://127.0.0.1:#{port}"}
  end

  defp look(ctx, url, own \\ []) do
    name = :"web#{System.unique_integer([:positive])}"
    path = Path.join(ctx.tmp_dir, "ledger.jsonl")
    start_supervised!({Session, name: name, loop: [ledger_path: path, tiers: [{Cascode.Tier.Abstain, []}]]})
    start_supervised!({Web, [session: name, source: "site", url: url, every: 20] ++ own})
    path
  end

  defp events(path),
    do: for(%{"entry" => %{"kind" => "event", "event" => e}} <- Ledger.read(path), do: {e["type"], e["data"]})

  defp until(path, want, tries \\ 300) do
    got = events(path)

    cond do
      got == want -> :ok
      tries == 0 -> flunk("#{inspect(got)} is not #{inspect(want)}")
      true -> Process.sleep(10) && until(path, want, tries - 1)
    end
  end

  test "a service that stops and comes back is told of when it does", ctx do
    {agent, url} = service({200, [], "ok"})
    path = look(ctx, url)
    up = {"web.up", %{"status" => 200, "was" => "unknown"}}
    until(path, [up])
    for _ <- 1..5, do: assert_receive({:asked, _}, 1_000)
    assert events(path) == [up]
    Agent.update(agent, fn _ -> {503, [], "no"} end)
    down = {"web.down", %{"status" => 503, "was" => "up"}}
    until(path, [up, down])
    Agent.update(agent, fn _ -> {200, [], "other"} end)
    until(path, [up, down, {"web.up", %{"status" => 200, "was" => "down"}}])
  end

  test "with a text, a page that changed is told of, and no more of it is read than that", ctx do
    {agent, url} = service({200, [], "one"})
    path = look(ctx, url, text: 5)
    first = {"web.up", %{"status" => 200, "text" => "one", "was" => "unknown"}}
    until(path, [first])
    # it goes on without end
    Agent.update(agent, fn _ ->
      fn _, socket ->
        HTTP.start(socket, 200, [])
        Enum.each(Stream.cycle([1]), fn _ -> HTTP.chunk(socket, String.duplicate("x", 1000)) end)
      end
    end)

    until(path, [first, {"web.changed", %{"status" => 200, "text" => "xxxxx"}}])
  end

  test "a redirect is followed at the same address, and never to another", ctx do
    {_, other} = service({200, [], "never"})

    here = fn r, socket ->
      if r.path == "/new",
        do: HTTP.respond(socket, 200, [], "here"),
        else: HTTP.respond(socket, 301, [{"location", "/new"}], "")
    end

    {agent, url} = service(here)
    path = look(ctx, url <> "/old", text: 10)
    first = {"web.up", %{"status" => 200, "text" => "here", "was" => "unknown"}}
    until(path, [first])
    Agent.update(agent, fn _ -> {302, [{"location", other <> "/stolen"}], ""} end)

    until(path, [
      first,
      {"web.down", %{"status" => 302, "error" => "it sends to another address, which is not followed", "was" => "up"}}
    ])

    refute_received {:asked, "/stolen"}
  end

  test "one that is not there, answers nonsense or never ends its answer is down, and nothing crashes", ctx do
    assert {:error, :econnrefused} = HTTP.ask("GET", "http://127.0.0.1:1/", [], "")
    assert HTTP.why(:econnrefused) == "connection refused"

    for {bytes, why} <- [
          {"no http at all\r\n\r\n", "not an answer in HTTP"},
          {"HTTP/1.1 200 OK\r\ncontent-length: -5x\r\n\r\n", "not an answer in HTTP"}
        ] do
      {_, url} = service(fn _, socket -> HTTP.chunk(socket, bytes) end)
      assert {:error, got} = HTTP.ask("GET", url, [], "")
      assert HTTP.why(got) == why
    end

    {_, url} = service(fn _, socket -> HTTP.start(socket, 200, []) && Process.sleep(5_000) end)
    assert {:error, :timeout} = HTTP.ask("GET", url, [], "", timeout: 100)
    path = look(ctx, "http://127.0.0.1:1/")
    until(path, [{"web.down", %{"error" => "connection refused", "was" => "unknown"}}])
  end

  test "an https address is asked with its certificate checked", _ctx do
    # a server whose certificate nobody vouches for
    {:ok, _} = Application.ensure_all_started(:ssl)
    key = [digest: :sha256, key: {:namedCurve, :secp256r1}]
    chain = %{root: key, intermediates: [], peer: key}
    %{server_config: config} = :public_key.pkix_test_data(%{server_chain: chain, client_chain: chain})
    {:ok, listener} = :ssl.listen(0, [reuseaddr: true, active: false, log_level: :error] ++ config)
    {:ok, {_, port}} = :ssl.sockname(listener)

    spawn_link(fn ->
      with({:ok, s} <- :ssl.transport_accept(listener), do: :ssl.handshake(s)) && Process.sleep(:infinity)
    end)

    assert {:error, {:tls_alert, {:unknown_ca, _}} = why} = HTTP.ask("GET", "https://127.0.0.1:#{port}/", [], "")
    assert HTTP.why(why) == "TLS: unknown_ca"
  end
end
