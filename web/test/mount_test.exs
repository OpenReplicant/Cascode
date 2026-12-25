defmodule CascodeWeb.MountTest do
  use ExUnit.Case, async: false
  import Phoenix.ConnTest
  import Phoenix.LiveViewTest
  alias CascodeWeb.Test.{HostEndpoint, Says}

  @endpoint HostEndpoint
  @moduletag :tmp_dir

  test "the pages mount under a path of a host's router, and their links keep to it", ctx do
    start_supervised!({Phoenix.PubSub, name: HostPubSub})

    start_supervised!(
      {HostEndpoint,
       pubsub_server: HostPubSub,
       secret_key_base: String.duplicate("s", 64),
       live_view: [signing_salt: "a-host-salt"],
       render_errors: [formats: [html: CascodeWeb.Standalone.ErrorHTML], layout: false],
       server: false}
    )

    loop = [ledger_path: Path.join(ctx.tmp_dir, "l.jsonl"), tiers: [{Says, does: &answer/1}]]
    start_supervised!({Cascode.Session, [loop: loop, name: :host_session]})
    {:ok, id} = Cascode.Session.say(:host_session, "hi")
    turn = Cascode.Session.await(:host_session, id, 5_000)

    {:ok, view, html} = live(build_conn(), "/team/helper")
    assert html =~ "<title>Helper</title>" or html =~ "Helper"
    assert has_element?(view, ~s(nav a[href="/team/helper/decisions"]))
    assert has_element?(view, ~s(nav a[href="/team/helper/"][aria-current=page]))
    assert html =~ ~s(href="/team/helper/assets/app.css")
    assert get(build_conn(), "/team/helper/assets/app.js").status == 200
    assert get(build_conn(), "/team/helper/assets/phoenix.min.js").status == 200
    assert get(build_conn(), "/assets/app.js").status == 404

    {:ok, view, _} = live(build_conn(), "/team/helper/decisions")
    assert has_element?(view, ~s(a[href="/team/helper/"]), "Chat")
    assert has_element?(view, ~s(a[aria-current=page][href="/team/helper/decisions"]))

    {:ok, view, _} = live(build_conn(), "/team/helper/runs/#{turn.run || 1}")
    assert render(view) =~ "no run" or render(view) =~ "Chat"
    assert has_element?(view, ~s(a[href="/team/helper/"]))
  end

  defmodule Around do
    @moduledoc "A page of a host that has the chat inside it."
    use Phoenix.LiveView
    def mount(_, _, socket), do: {:ok, socket}

    def render(assigns) do
      ~H"""
      <h1>Around</h1>
      {live_render(@socket, CascodeWeb.ChatLive,
        id: "chat",
        session: CascodeWeb.beside(:host_session, title: "Helper", base: "http://127.0.0.1:1")
      )}
      """
    end
  end

  test "the chat works inside another page, which keeps its own heading and is not led away from", ctx do
    start_supervised!({Phoenix.PubSub, name: HostPubSub})

    start_supervised!(
      {HostEndpoint,
       pubsub_server: HostPubSub,
       secret_key_base: String.duplicate("s", 64),
       live_view: [signing_salt: "a-host-salt"],
       server: false}
    )

    loop = [ledger_path: Path.join(ctx.tmp_dir, "l.jsonl"), tiers: [{Says, does: &answer/1}]]
    start_supervised!({Cascode.Session, [loop: loop, name: :host_session]})
    {:ok, page, _} = live_isolated(build_conn(), Around)
    chat = find_live_child(page, "chat")
    chat |> form("#say", text: "hello there") |> render_submit()
    [turn] = Cascode.Session.view(:host_session).turns
    Cascode.Session.await(:host_session, turn.id, 5_000)
    # the answer is there before the page has heard of it
    html = shown(page, "hello there")
    assert [_] = Regex.scan(~r/<h1/, html)
    refute html =~ "data-phx-link"
    assert has_element?(chat, ~s(.cascode.inside a[href="http://127.0.0.1:1/decisions"][target=_blank]))
    # with nowhere to go there are no links
    assert %{"cascode" => %{"base" => nil}} = CascodeWeb.beside(:host_session)
  end

  test "its style touches nothing outside it" do
    css =
      :cascode_web |> Application.app_dir("priv/static/app.css") |> File.read!() |> String.replace(~r{/\*.*?\*/}s, "")

    outer = css |> strip() |> then(&Regex.scan(~r/([^{}]+)\{\}/, &1)) |> Enum.map(fn [_, name] -> String.trim(name) end)
    assert Enum.sort(outer) == [".cascode", ".cascode-page", ".cascode-page .cascode", ":root"]
  end

  # the rules at the top level, emptied
  defp strip(css) do
    {out, _} =
      css
      |> String.graphemes()
      |> Enum.reduce({[], 0}, fn
        "{", {out, 0} -> {["{" | out], 1}
        "{", {out, n} -> {out, n + 1}
        "}", {out, 1} -> {["}" | out], 0}
        "}", {out, n} -> {out, n - 1}
        c, {out, 0} -> {[c | out], 0}
        _, acc -> acc
      end)

    out |> Enum.reverse() |> Enum.join()
  end

  defp answer(%{"text" => text}), do: {:answer, text, 0.8, %{"model" => "m"}}

  defp shown(page, words, tries \\ 100) do
    html = render(page)

    cond do
      html =~ words -> html
      tries == 0 -> flunk("not shown: #{words}")
      true -> Process.sleep(20) && shown(page, words, tries - 1)
    end
  end
end
