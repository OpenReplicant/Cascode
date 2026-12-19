import Config

config :cascode,
  # the ledger file; append-only, one JSON object per line
  ledger_path: "var/ledger.jsonl",
  # where cells run: Cascode.Placement.Local (Registry and DynamicSupervisor on this node); :syn or Horde later
  placement: Cascode.Placement.Local,
  # System 2 behind one wrapper: {backend module, options}. The ACP backend over OpenCode comes in build step 5.
  system2: {Cascode.System2.Unconfigured, []},
  system2_timeout_ms: 60_000,
  # the top supervisor's restart intensity (OTP's default): more restarts than this escalates and stops the app
  restart_intensity: {3, 5}

import_config "#{config_env()}.exs"
