import Config

config :cascode,
  # the ledger file; append-only, one JSON object per line
  ledger_path: "var/ledger.jsonl",
  # where cells run: Cascode.Placement.Local (Registry and DynamicSupervisor on this node); :syn or Horde later
  placement: Cascode.Placement.Local,
  # System 2 behind one wrapper: {backend module, options}. The ACP backend over OpenCode comes in build step 5.
  system2: {Cascode.System2.Unconfigured, []},
  system2_timeout_ms: 60_000,
  # every supervisor's restart intensity, {restarts, seconds} (OTP's default): more restarts than this in that
  # window escalates to the parent supervisor, and at the top stops the app
  restart_intensity: {3, 5}

import_config "#{config_env()}.exs"
