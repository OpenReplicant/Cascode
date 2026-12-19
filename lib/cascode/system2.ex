defmodule Cascode.System2 do
  @moduledoc """
  The System 2 tier: one wrapper in front of whichever LLM agent is configured, so the loop never talks to a
  harness directly.

  A run sends the backend a request: the input, the advertised tools (the small starter set plus `find_tools`,
  `Cascode.System2.Tools`) and the context, after the instance's context manager has prepared it
  (`Cascode.System2.ContextManager`). The backend (`Cascode.System2.Backend`, configured as `{module, opts}`)
  answers `{:ok, %{"action" => ..., "confidence" => ..., "steps" => [...]}}` or an error. Each run is capped by
  `:system2_timeout_ms` and runs in its own process, so a backend that hangs or crashes returns an error rather
  than taking the wrapper down. The ACP backend over OpenCode comes in build step 5.
  """
  use GenServer

  alias Cascode.Config

  def start_link(config), do: GenServer.start_link(__MODULE__, config.name, name: name(config.name))

  @doc false
  def name(instance), do: Module.concat(instance, System2)

  @doc "Asks System 2 to decide an input."
  def run(instance \\ Cascode, input) do
    GenServer.call(name(instance), {:run, input}, Config.get(instance).system2_timeout_ms + 5_000)
  end

  @doc "How many runs this wrapper has made since it started."
  def runs(instance \\ Cascode), do: GenServer.call(name(instance), :runs)

  @doc "The request a backend gets for `input`, after the context manager: `%{input, tools, context}`."
  def request(%Config{} = config, input) do
    request = %{input: input, tools: config.tools, context: []}
    config.context_manager.prepare(request, config)
  end

  @impl true
  def init(instance), do: {:ok, %{instance: instance, runs: 0}}

  @impl true
  def handle_call({:run, input}, _from, s) do
    config = Config.get(s.instance)
    {backend, opts} = config.system2
    {pid, ref} = spawn_monitor(fn -> exit({:result, backend.run(request(config, input), opts)}) end)

    result =
      receive do
        {:DOWN, ^ref, :process, ^pid, {:result, {:ok, %{"action" => a} = r}}} when is_binary(a) -> {:ok, r}
        {:DOWN, ^ref, :process, ^pid, {:result, {:error, _} = e}} -> e
        {:DOWN, ^ref, :process, ^pid, {:result, other}} -> {:error, {:bad_reply, other}}
        {:DOWN, ^ref, :process, ^pid, reason} -> {:error, {:crashed, reason}}
      after
        config.system2_timeout_ms ->
          Process.exit(pid, :kill)
          receive do: ({:DOWN, ^ref, :process, ^pid, _} -> :ok)
          {:error, :timeout}
      end

    {:reply, result, %{s | runs: s.runs + 1}}
  end

  def handle_call(:runs, _from, s), do: {:reply, s.runs, s}
end
