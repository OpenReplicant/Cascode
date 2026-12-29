defmodule Cascode.System2.Backend do
  @moduledoc """
  What runs System 2's loop (ask the model, run the tools it calls, ask again): Cascode itself, or a harness it passes the
  task to. A backend is a module with one of three functions. The caps, the privacy check, the context manager, the tools
  and the ledger are the run's (`Cascode.System2.Run`), and are the same for the first two.

  - `run/2` is the loop in Elixir, in a process of its own: `Cascode.System2.Loop`, or one built on an agent library. It
    returns the answer, and reaches the model and the tools only through the two functions it is given.
  - `launch/2` names a program that speaks the Agent Client Protocol on its standard input and output, such as
    `Cascode.System2.OpenCode`. It is told where the model is and gets the tools as an MCP server.
    One that asks a model of its own instead, such as `Cascode.System2.ClaudeCode`, says so with `:for`, the tasks it may be
    given (`[:open]`: none that is private), since the run cannot check its calls to the model. `:session` is added to the
    request that opens its session.
  - `connect/1` names the Unix socket of an agent that runs elsewhere with tools and a model of its own:
    `Cascode.System2.Remote`, which says what the run still holds.
  """

  @typedoc """
  What `run/2` is given: the task, the conversation to start from, which ends with it (or with a sub-agent's report on it), the system prompt, the model's name
  and the tools as a chat request lists them.

  `ask.(request)` sends one chat request (the conversation so far; the run puts its prompt first) and returns the reply as
  `Cascode.System2.Reply` reads it. An error is final: the model failed, or the run has passed a cap. `call.(name,
  arguments)` runs one tool and returns the text for the model, whether or not the tool succeeded. `added.()` returns what a
  person said since it was last asked (`Cascode.add/2`), for the next request.
  """
  @type run :: %{
          task: String.t(),
          messages: [map],
          prompt: String.t(),
          model: String.t(),
          tools: [map],
          ask: (map -> {:ok, map} | {:error, String.t()}),
          call: (String.t(), term -> String.t()),
          added: (-> [String.t()])
        }

  @typedoc "What `launch/2` is told. `:time` is in ms."
  @type about :: %{
          model_url: String.t(),
          model: String.t(),
          token: String.t(),
          prompt: String.t(),
          home: String.t(),
          time: integer,
          steps: integer
        }

  @callback run(run, opts :: keyword) :: {:ok, String.t()} | {:error, String.t()}
  @callback launch(about, opts :: keyword) :: %{
              required(:cmd) => String.t(),
              required(:args) => [String.t()],
              required(:env) => %{String.t() => String.t()},
              optional(:session) => map,
              optional(:for) => [:private | :open]
            }
  @callback connect(opts :: keyword) :: %{socket: String.t(), cwd: String.t(), for: [:private | :open]}
  @optional_callbacks run: 2, launch: 2, connect: 1

  @doc """
  The harness for `model`, as `{module, opts}`: what `backend: {:acp, opts}` stands for. Claude Code for Anthropic's own models under their own
  names (`claude-...`), Goose for every other. `opts` has the options of each under its name:
  `{:acp, goose: [cmd: "/path/to/goose"], claude: [cmd: "/path/to/claude-agent-acp"]}`.
  """
  def harness("claude-" <> _, opts), do: {Cascode.System2.ClaudeCode, opts[:claude] || []}
  def harness(_model, opts), do: {Cascode.System2.Goose, opts[:goose] || []}
end
