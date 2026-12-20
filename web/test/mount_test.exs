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

  defp answer(%{"text" => text}), do: {:answer, text, 0.8, %{"model" => "m"}}
end
