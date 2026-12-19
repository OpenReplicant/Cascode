defmodule Cascode.System2.OpenCode do
  @moduledoc """
  OpenCode as System 2's backend: `opencode acp` (checked with 1.19.6).

      backend: {Cascode.System2.OpenCode, cmd: "/path/to/opencode"}

  A backend is a module with `launch(run, opts)`, which returns the program to start: `%{cmd:, args:, env:}`. It is told
  `:model_url`, `:model`, `:token`, `:prompt`, `:home` and `:time` (ms); the tools reach it through ACP.

  The whole configuration goes in one environment variable: one agent whose permissions deny every tool but Cascode's,
  one provider (the run's own address), and no compaction, plugins, language servers, sharing or updates. Its `steps`
  setting is not used: it only asks the model to stop, in a message written as the model's own, and carries on when
  the model calls a tool anyway. The run counts turns instead.

  Options: `:cmd` (default `opencode`), `:context` (the model's context in tokens, default 65,536) and `:output` (the
  most a reply may be, default 8192).
  """

  def launch(run, opts) do
    only_ours = %{"*" => "deny", "cascode_*" => "allow"}

    model = %{
      "name" => run.model,
      "tool_call" => true,
      "reasoning" => true,
      "limit" => %{"context" => opts[:context] || 65_536, "output" => opts[:output] || 8192}
    }

    config = %{
      "model" => "cascode/system2",
      "small_model" => "cascode/system2",
      "enabled_providers" => ["cascode"],
      "provider" => %{
        "cascode" => %{
          "npm" => "@ai-sdk/openai-compatible",
          "options" => %{"baseURL" => run.model_url, "apiKey" => run.token},
          "models" => %{"system2" => model}
        }
      },
      "default_agent" => "system2",
      "agent" => %{
        "system2" => %{"mode" => "primary", "prompt" => run.prompt, "permission" => only_ours},
        "title" => %{"disable" => true}
      },
      "permission" => only_ours,
      "compaction" => %{"auto" => false, "prune" => false},
      "experimental" => %{"mcp_timeout" => run.time},
      "autoupdate" => false,
      "share" => "disabled",
      "snapshot" => false,
      "lsp" => false,
      "formatter" => false
    }

    off = ~w(PROJECT_CONFIG CLAUDE_CODE MODELS_FETCH DEFAULT_PLUGINS LSP_DOWNLOAD AUTOUPDATE EXTERNAL_SKILLS)

    env =
      Map.new(off, &{"OPENCODE_DISABLE_" <> &1, "1"})
      |> Map.merge(%{
        "HOME" => run.home,
        "OPENCODE_CONFIG_CONTENT" => Cascode.JSON.encode!(config),
        # OpenCode fetches its plugin package from npm into a new home; nothing here uses it
        "npm_config_offline" => "true"
      })

    %{cmd: opts[:cmd] || "opencode", args: ["acp", "--pure"], env: env}
  end
end
