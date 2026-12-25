# The loop with no model and no network: an input goes down the exact cache and a rule, and only then to a "model",
# here a few lines that always say the same, served on 127.0.0.1. Then the ledger is printed.
#
#     mix run examples/offline.exs                    # in a clone
#     mix run deps/cascode/examples/offline.exs       # in a project that depends on Cascode

# a scripted model: it answers every request as an OpenAI-compatible server would
{_, port} =
  Cascode.HTTP.serve(fn _request, socket ->
    message = %{"role" => "assistant", "content" => ~s({"action": "refund", "confidence": 0.7})}

    reply = %{
      "choices" => [%{"message" => message, "finish_reason" => "stop"}],
      "usage" => %{"prompt_tokens" => 100, "completion_tokens" => 10}
    }

    Cascode.HTTP.respond(socket, 200, [{"content-type", "application/json"}], Cascode.JSON.encode!(reply))
  end)

ledger = Path.join(System.tmp_dir!(), "cascode-offline-example.jsonl")
File.rm(ledger)

rules = [
  %{"when" => %{"field" => "text", "matches" => "(?i)opening hours"}, "action" => "send_hours", "confidence" => 1.0}
]

tiers = [
  {Cascode.Tier.ExactCache, []},
  {Cascode.Tier.RuleMatch, rules: rules},
  {
    Cascode.Tier.System2,
    # a task is private unless it says otherwise, and a private one only goes to providers named here
    gateway: "http://127.0.0.1:#{port}/v1",
    model: "local/scripted",
    local: ["local"],
    actions: ["refund", "send_hours", "hand_over"]
  }
]

{:ok, loop} = Cascode.new(ledger_path: ledger, tiers: tiers)

# a rule knows this one
{%{"tier" => "rule_match"}, loop} = Cascode.decide(loop, %{"text" => "What are your opening hours?"})

# nothing cheap knows this one, so the model is asked
input = %{"text" => "I was charged twice for order 7"}
{%{"tier" => "system2", "action" => action}, loop} = Cascode.decide(loop, input)

# a person agrees: the answer is taught, and the same input is then answered from the cache
{:ok, loop} = Cascode.teach(loop, input, %{"action" => action, "confidence" => 0.9}, "person")
{%{"tier" => "exact_cache"}, loop} = Cascode.decide(loop, input)
Cascode.close(loop)

IO.puts("The ledger, #{ledger}:\n")

for %{"seq" => seq, "entry" => entry} <- Cascode.Ledger.read(ledger) do
  about =
    for key <- ~w(step tier action confidence source reason), value = entry[key], do: "#{key}=#{value}"

  IO.puts("#{seq}  #{String.pad_trailing(entry["kind"], 10)} #{Enum.join(about, "  ")}")
end

{:ok, lines} = Cascode.Ledger.verify(ledger)
IO.puts("\nThe hash chain holds over all #{lines} lines.")
