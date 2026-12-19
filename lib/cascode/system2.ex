defmodule Cascode.System2 do
  @moduledoc """
  The System 2 wrapper: one process in front of whichever LLM agent is configured, so the cascade never talks to a
  harness directly.

  The backend is `config :cascode, :system2, {module, opts}`, a `Cascode.System2.Backend`. Each run is capped by
  `:system2_timeout_ms` and runs in its own process, so a backend that hangs or crashes returns an error rather
  than taking the wrapper down. Build step 5 adds the ACP backend over OpenCode, with its memory off, a tool
  allowlist and per-run caps.
  """
  use GenServer

  def start_link(opts \\ []), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @doc "Asks System 2 to decide a situation: `{:ok, %{\"action\" => action, ...}}` or `{:error, reason}`."
  def run(situation) do
    GenServer.call(__MODULE__, {:run, situation}, timeout() + 5_000)
  end

  @doc "How many runs this process has made since it started."
  def runs, do: GenServer.call(__MODULE__, :runs)

  defp timeout, do: Application.fetch_env!(:cascode, :system2_timeout_ms)

  @impl true
  def init(_opts), do: {:ok, %{runs: 0}}

  @impl true
  def handle_call({:run, situation}, _from, s) do
    {backend, opts} = Application.fetch_env!(:cascode, :system2)
    {pid, ref} = spawn_monitor(fn -> exit({:result, backend.run(situation, opts)}) end)
    t = timeout()

    result =
      receive do
        {:DOWN, ^ref, :process, ^pid, {:result, {:ok, %{"action" => a} = r}}} when is_binary(a) -> {:ok, r}
        {:DOWN, ^ref, :process, ^pid, {:result, {:error, _} = e}} -> e
        {:DOWN, ^ref, :process, ^pid, {:result, other}} -> {:error, {:bad_reply, other}}
        {:DOWN, ^ref, :process, ^pid, reason} -> {:error, {:crashed, reason}}
      after
        t ->
          Process.exit(pid, :kill)
          receive do: ({:DOWN, ^ref, :process, ^pid, _} -> :ok)
          {:error, :timeout}
      end

    {:reply, result, %{s | runs: s.runs + 1}}
  end

  def handle_call(:runs, _from, s), do: {:reply, s.runs, s}
end
