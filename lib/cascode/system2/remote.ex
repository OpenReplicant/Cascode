defmodule Cascode.System2.Remote do
  @moduledoc """
  An agent that something else runs, such as a coding harness in a container, as the backend of a sub-agent. It is reached
  at a Unix socket, where it speaks the Agent Client Protocol.

      delegates: %{"coder" => [class: "coding", description: "changes a repository and returns a patch",
                               backend: {Cascode.System2.Remote, socket: "/run/coder/acp.sock", cwd: "/work", for: [:private]}]}

  It has its own tools, its own prompt and its own way to a model, so this run's prompt, tools, context manager and check
  of the model do not reach it: whoever runs it holds it to what it may do. What the run keeps:

  - the time, and the caps on steps and tokens, counted from what the agent reports of its own calls;
  - the ledger: each of its model calls, each tool with its result (`backend_tool`), and its changes;
  - whether the task may go there: `:for`, as for a tool of the catalog (`[:private]` when all it uses is on this machine,
    `[:open]` when nothing it can read is private). A task that is not among them is refused.

  When the agent is done, or has passed a cap, the run closes its side. The agent's keeper then says what was changed, in one
  message that the model has no part in:

      {"jsonrpc": "2.0", "method": "_changes",
       "params": {"changes": [{"repository": "repos/x", "base": "<commit>", "patch": "<git diff>"}]}}

  It goes into the ledger as the step `changes`, and after the agent's report. Nothing here applies a patch.

  Options: `:socket`, `:cwd` (the folder there that it works in) and `:for`.
  """
  @behaviour Cascode.System2.Backend

  @impl true
  def connect(opts) do
    unless match?([_ | _], opts[:for]) and opts[:for] -- [:private, :open] == [],
      do: raise(ArgumentError, "#{inspect(__MODULE__)} must say which tasks it is for: [:private], [:open] or both")

    %{socket: Cascode.Options.fetch!(opts, :socket), cwd: Cascode.Options.fetch!(opts, :cwd), for: opts[:for]}
  end
end
