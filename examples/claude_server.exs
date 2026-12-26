# Your own programs on this machine use Claude through your own signed-in Claude Code, by OpenAI's chat API. For one person with
# their own subscription; offering it to others is not allowed. Read docs/claude-server.md first.
#
#     export CLAUDE_SERVER_KEY=$(openssl rand -hex 24)     # what your programs give as their API key
#     mix run examples/claude_server.exs
{:ok, server} = Cascode.ClaudeServer.start_link(Cascode.ClaudeServer.from_env())

# stopped in good order, it takes the programs it started along
System.trap_signal(:sigterm, fn ->
  GenServer.stop(server)
  System.halt(0)
end)

IO.puts("Claude is at port #{Cascode.ClaudeServer.port(server)}, under /v1 (Ctrl+C twice stops)")
Process.sleep(:infinity)
