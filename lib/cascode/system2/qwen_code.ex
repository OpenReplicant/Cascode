defmodule Cascode.System2.QwenCode do
  @moduledoc """
  Qwen Code as System 2's backend: `qwen --acp` (checked with 0.30.6).

      backend: {Cascode.System2.QwenCode, cmd: "/path/to/qwen"}

  Its settings go in a file in the run's home, read as the system's settings, which nothing overrides: one provider (the
  run's own address), its own tools off, Cascode's tools listed from the start and approved, and no retries, compaction,
  memory, updates or statistics.

  Options: `:cmd` (default `qwen`), `:context` (the model's context in tokens, default 65,536) and `:output` (the most a
  reply may be, default 8192).
  """
  @behaviour Cascode.System2.Backend

  # `tools.core` turns off the tools it names by rule; these are the ones it does not cover
  @off ~w(agent list_agents skill tool_search tool_call task_stop send_message monitor enter_plan_mode exit_plan_mode
          ask_user_question enter_worktree exit_worktree get_goal update_goal prune_tool_result record_artifact
          report_findings)

  @impl true
  def launch(run, opts) do
    settings = %{
      "general" => %{"enableAutoUpdate" => false},
      "privacy" => %{"usageStatisticsEnabled" => false},
      "telemetry" => %{"enabled" => false},
      "security" => %{"auth" => %{"selectedType" => "openai"}},
      "model" => %{
        "name" => run.model,
        "catalogRefresh" => false,
        "skipNextSpeakerCheck" => true,
        "skipStartupContext" => true,
        "generationConfig" => %{
          "maxRetries" => 0,
          "timeout" => run.time,
          "contextWindowSize" => opts[:context] || 65_536,
          "samplingParams" => %{"max_tokens" => opts[:output] || 8192}
        }
      },
      "context" => %{"autoCompactThreshold" => 1},
      "memory" => %{
        "enableManagedAutoMemory" => false,
        "enableManagedAutoDream" => false,
        "enableAutoSkill" => false
      },
      "permissions" => %{"allow" => ["mcp__cascode"]},
      "tools" => %{
        "approvalMode" => "default",
        "core" => ["none"],
        "disabled" => @off,
        "toolSearch" => %{"enabled" => false}
      }
    }

    path = Path.join(run.home, "qwen-settings.json")
    File.write!(path, Cascode.JSON.encode!(settings))

    env = %{
      "HOME" => run.home,
      "QWEN_CODE_SYSTEM_SETTINGS_PATH" => path,
      # without it the first request leaves before the tools have arrived
      "QWEN_CODE_LEGACY_MCP_BLOCKING" => "1",
      "OPENAI_BASE_URL" => run.model_url,
      "OPENAI_API_KEY" => run.token,
      "OPENAI_MODEL" => run.model
    }

    %{cmd: opts[:cmd] || "qwen", args: ["--acp", "--system-prompt", run.prompt], env: env}
  end
end
