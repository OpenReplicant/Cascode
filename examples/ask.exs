# One question to a real model, through any server that speaks the OpenAI chat API over http://.
#
#     export CASCODE_GATEWAY=http://127.0.0.1:8080/v1   # the server's address, up to /v1
#     export CASCODE_MODEL=my-model                     # the model's name, as the server knows it
#     export CASCODE_API_KEY=...                        # only if the server asks for one
#     mix run examples/ask.exs "Name three prime numbers."
gateway = System.get_env("CASCODE_GATEWAY") || raise "set CASCODE_GATEWAY, such as http://127.0.0.1:8080/v1"
model = System.get_env("CASCODE_MODEL") || raise "set CASCODE_MODEL to a model the gateway serves"

# Cascode wants a second key, one the gateway holds to local models, for private tasks. This example has one key.
keys = if key = System.get_env("CASCODE_API_KEY"), do: [api_key: key, private_key: key], else: []

{:ok, loop} =
  Cascode.new(
    ledger_path: "var/ask.jsonl",
    tiers: [{Cascode.Tier.ExactCache, []}, {Cascode.Tier.System2, [gateway: gateway, model: model] ++ keys}]
  )

text = if System.argv() == [], do: "Say hello in one sentence.", else: Enum.join(System.argv(), " ")

# A task is private unless it says otherwise, and a private one only goes to the providers named in `:local`. This
# example does not know where your model runs, so it says the question is not private.
{decision, _loop} = Cascode.decide(loop, %{"text" => text, "private" => false})
by = decision["by"]

case decision do
  %{"action" => nil} -> IO.puts("No answer: #{by["reason"]}")
  _ -> IO.puts("#{by["text"] || decision["action"]}\n\n(#{decision["tier"]}, #{by["tokens"]} tokens, #{by["ms"]} ms)")
end

IO.puts("Every step is in var/ask.jsonl.")
