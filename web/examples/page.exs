# The pages on a session of its own, on 127.0.0.1. Without a model it answers what its one rule knows ("opening
# hours") and says when no level knows an answer. With CASCODE_GATEWAY and CASCODE_MODEL set it asks that model.
#
#     export PAGE_PASSWORD=...                              # 12 characters or more; any user name signs in with it
#     mix run examples/page.exs                   # in web/
#     mix run deps/cascode_web/web/examples/page.exs   # in a project that depends on cascode_web
password = System.get_env("PAGE_PASSWORD") || raise "set PAGE_PASSWORD, 12 characters or more"
port = String.to_integer(System.get_env("PAGE_PORT", "8110"))

rule = %{
  "when" => %{"field" => "text", "matches" => "(?i)opening hours"},
  "action" => "We are open from 9 to 17 on weekdays.",
  "confidence" => 1.0
}

# a function, so that the key is in no child specification or crash report
loop = fn ->
  model =
    case {System.get_env("CASCODE_GATEWAY"), System.get_env("CASCODE_MODEL")} do
      {gateway, model} when is_binary(gateway) and is_binary(model) ->
        keys = if key = System.get_env("CASCODE_API_KEY"), do: [api_key: key, private_key: key], else: []
        [{Cascode.Tier.System2, [gateway: gateway, model: model] ++ keys}]

      _ ->
        []
    end

  [
    ledger_path: "var/page.jsonl",
    tiers: [{Cascode.Tier.ExactCache, []}, {Cascode.Tier.RuleMatch, rules: [rule]}] ++ model
  ]
end

{:ok, _} =
  Supervisor.start_link(
    [
      # "private" => false: this example does not know where your model runs, and a private task only goes to the
      # providers named in System 2's `:local`
      {Cascode.Session, name: :assistant, loop: loop, input: %{"private" => false}},
      {CascodeWeb, session: :assistant, password: password, port: port}
    ],
    strategy: :one_for_one
  )

IO.puts("The pages are at http://127.0.0.1:#{port} (Ctrl+C twice stops)")
# the pages live as long as this script does
Process.sleep(:infinity)
