import Config

config :cascode,
  ledger_path: "_build/test/ledger.jsonl",
  system2: {Cascode.System2.Scripted, reply: %{"action" => "ask"}},
  system2_timeout_ms: 1_000,
  # the restart test kills every child in turn within a second; the default would rightly escalate
  restart_intensity: {100, 5}

config :logger, level: :warning
