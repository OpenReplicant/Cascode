defmodule Cascode.System2.ClaudeCode do
  @moduledoc """
  Claude Code as System 2's backend, over the Agent Client Protocol: `claude-agent-acp` (npm
  `@agentclientprotocol/claude-agent-acp`, checked with 0.119.2 and Claude Code 2.1.355).

      {Cascode.Tier.System2, gateway: url, model: "claude-haiku-5-5", open: [:workspace], unmarked: :open,
       backend: {Cascode.System2.ClaudeCode, cmd: "/path/to/claude-agent-acp", claude: "/path/to/claude"}}

  Its own tools are off and it gets Cascode's, so what may be read is the run's to say and each call is in the ledger. It
  starts without the settings, plugins, hooks, memory and MCP servers of whoever is signed in, and keeps no session.

  **It reaches its model by itself**, signed in as the user this runs as, and not through the gateway. So the run cannot
  check a call as it leaves: a private task is refused, unless `:for` says otherwise. It counts what Claude Code reports when
  it has answered (one step `model` for the whole run; the cost is Claude Code's own figure at list prices, also on a
  subscription). The cap on steps is handed to Claude Code; the cap on tokens is only seen afterwards, and a run past it fails; the time is
  the run's. Of a run that was stopped it knows the cost and the least it can have read.

  Options: `:cmd` (default `claude-agent-acp`), `:claude` (Claude Code's program, when it is not the adapter's own), `:for`
  (default `[:open]`) and `:effort`.
  """
  @behaviour Cascode.System2.Backend

  @impl true
  def launch(run, opts) do
    options = %{
      "model" => run.model,
      "tools" => [],
      "allowedTools" => ["mcp__cascode"],
      "allowDangerouslySkipPermissions" => false,
      # `@path` in a message is read by the program itself, without a tool: only this keeps it from any file of the user's
      "settings" => %{"permissions" => %{"deny" => ["Read"]}},
      "settingSources" => [],
      "strictMcpConfig" => true,
      "persistSession" => false,
      "maxTurns" => run.steps
    }

    options = if opts[:effort], do: Map.put(options, "effort", opts[:effort]), else: options

    env = %{
      # its sign-in is there
      "HOME" => System.get_env("HOME") || run.home,
      "CLAUDE_AGENT_ACP_PROTOCOL" => "v1",
      "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC" => "1"
    }

    %{
      cmd: opts[:cmd] || "claude-agent-acp",
      args: [],
      env: if(opts[:claude], do: Map.put(env, "CLAUDE_CODE_EXECUTABLE", opts[:claude]), else: env),
      session: %{"_meta" => %{"systemPrompt" => run.prompt, "claudeCode" => %{"options" => options}}},
      for: opts[:for] || [:open]
    }
  end
end
