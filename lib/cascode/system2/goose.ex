defmodule Cascode.System2.Goose do
  @moduledoc """
  Goose as System 2's backend: `goose acp` (1.64.0; checked by itself over the protocol, not yet as started here). It is the harness that `backend: {:acp, opts}` takes for any model but
  Anthropic's own, which go to Claude Code (`Cascode.System2.Backend.harness/2`).

      backend: {Cascode.System2.Goose, cmd: "/path/to/goose"}

  All its own extensions are off, so it has Cascode's tools and one of its own that reads skills from the run's empty home. It
  keeps no key and sends no statistics, and does not ask the model for a name for the talk: that call takes the model server's cache
  from the talk itself. Its caps are the run's.

  Options: `:cmd` (default `goose`) and `:context` (the model's context in tokens, default 65,536).
  """
  @behaviour Cascode.System2.Backend

  # each is on unless its settings say no
  @off ~w(analyze apps chatrecall code_execution developer extensionmanager orchestrator skills summon todo tom)

  @impl true
  def launch(run, opts) do
    folder = Path.join(run.home, "goose")
    File.mkdir_p!(Path.join(folder, "config"))

    off =
      for name <- @off, into: %{} do
        {name, %{"type" => "platform", "name" => name, "description" => "", "bundled" => true, "enabled" => false}}
      end

    # JSON is YAML too
    File.write!(Path.join(folder, "config/config.yaml"), Cascode.JSON.encode!(%{"extensions" => off}))
    at = URI.parse(run.model_url)

    env = %{
      "HOME" => run.home,
      "GOOSE_PATH_ROOT" => folder,
      "GOOSE_PROVIDER" => "openai",
      "GOOSE_MODEL" => run.model,
      "OPENAI_HOST" => URI.to_string(%{at | path: nil}),
      "OPENAI_BASE_PATH" => String.trim_leading(at.path || "", "/") <> "/chat/completions",
      "OPENAI_API_KEY" => run.token,
      "GOOSE_MODE" => "auto",
      "GOOSE_MAX_TURNS" => to_string(run.steps),
      "GOOSE_CONTEXT_LIMIT" => to_string(opts[:context] || 65_536),
      "GOOSE_DISABLE_SESSION_NAMING" => "true",
      "GOOSE_DISABLE_KEYRING" => "1",
      "GOOSE_TELEMETRY_ENABLED" => "false"
    }

    %{cmd: opts[:cmd] || "goose", args: ["acp"], env: env}
  end
end
