# Two environments and their pages, on 127.0.0.1, without a model or a key:
#
# - assistant, a chat. It answers what its one rule knows ("opening hours") and says when no level knows an answer. With
#   CASCODE_GATEWAY and CASCODE_MODEL set it asks that model;
# - watch, which is no chat: two services are looked at, and one that stops is started again. The services are made up, and
#   are served by this script, nine ports above the pages (8119). The shop stops every minute.
#
# Each is described by a file in examples/environments; docs/environments.md says how.
#
#     export PAGE_PASSWORD=...                              # 12 characters or more; any user name signs in with it
#     mix run examples/page.exs                   # in web/
#     mix run deps/cascode_web/web/examples/page.exs   # in a project that depends on cascode_web
password = System.get_env("PAGE_PASSWORD") || raise "set PAGE_PASSWORD, 12 characters or more"
port = String.to_integer(System.get_env("PAGE_PORT", "8110"))

defmodule Example.Services do
  @moduledoc "The made-up services: GET /shop and /mail say whether they run, and a POST starts one again."
  use Plug.Router
  plug :match
  plug :dispatch

  def child_spec(port) do
    for name <- ["shop", "mail"], do: :persistent_term.put({__MODULE__, name}, true)
    Bandit.child_spec(plug: __MODULE__, port: port, ip: {127, 0, 0, 1}, startup_log: false)
  end

  def stop(name), do: :persistent_term.put({__MODULE__, name}, false)

  get "/:name" do
    if :persistent_term.get({__MODULE__, name}, false),
      do: send_resp(conn, 200, "ok"),
      else: send_resp(conn, 503, "stopped")
  end

  post("/disk/clean", do: send_resp(conn, 204, ""))

  post "/:name/start" do
    :persistent_term.put({__MODULE__, name}, true)
    send_resp(conn, 204, "")
  end
end

read = fn name ->
  text = File.read!(Path.join([__DIR__, "environments", name <> ".json"]))
  # the services are where this script serves them
  text |> String.replace("127.0.0.1:8119", "127.0.0.1:#{port + 9}") |> JSON.decode!()
end

# a description is a map, so a program can add to it. A key is named and never in it
model =
  case {System.get_env("CASCODE_GATEWAY"), System.get_env("CASCODE_MODEL")} do
    {gateway, model} when is_binary(gateway) and is_binary(model) ->
      key = if System.get_env("CASCODE_API_KEY", "") != "", do: "CASCODE_API_KEY"
      keys = if key, do: %{"key" => key, "private_key" => key}, else: %{}

      # "private" => false: this example does not know where your model runs, and a private task only goes to the
      # providers named in "local"
      [Map.merge(%{"level" => "model", "gateway" => gateway, "model" => model, "private" => false}, keys)]

    _ ->
      []
  end

{:ok, _} =
  Supervisor.start_link(
    [
      {Example.Services, port + 9},
      # its ledger is where this example's always was
      {Cascode.Environment, from: Map.update!(read.("assistant"), "levels", &(&1 ++ model)), ledger: "var/page.jsonl"},
      {Cascode.Environment, from: read.("watch")},
      {CascodeWeb, environments: ["assistant", "watch"], password: password, port: port}
    ],
    strategy: :one_for_one
  )

IO.puts("The pages are at http://127.0.0.1:#{port} (Ctrl+C twice stops)")

# the services have their mishaps for as long as this script lives, and so have the pages
Process.sleep(20_000)
Example.Services.stop("mail")

for _ <- Stream.cycle([1]) do
  Example.Services.stop("shop")
  Process.sleep(60_000)
end
