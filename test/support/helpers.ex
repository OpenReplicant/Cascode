defmodule Cascode.TestHelpers do
  @moduledoc false
  import ExUnit.Callbacks, only: [start_supervised!: 1]

  @doc "Starts a Cascode instance with a fresh name and a ledger in `dir`; returns its name."
  def start_cascode(dir, opts \\ []) do
    name = Module.concat(Cascode.Test, "I#{System.unique_integer([:positive])}")
    opts = Keyword.merge([name: name, ledger_path: Path.join(dir, "ledger.jsonl")], opts)
    start_supervised!({Cascode, opts})
    name
  end

  @doc "Waits until `f` returns a truthy value (or raises after `ms`), returning it."
  def eventually(f, ms \\ 2_000), do: loop(f, System.monotonic_time(:millisecond) + ms)

  defp loop(f, deadline) do
    v =
      try do
        f.()
      catch
        :exit, _ -> nil
      end

    cond do
      v not in [nil, false] -> v
      System.monotonic_time(:millisecond) > deadline -> raise "condition not met in time"
      true -> Process.sleep(10) && loop(f, deadline)
    end
  end

  @doc "Kills a registered process and waits for its supervisor to start a new one; returns the new pid."
  def kill_and_wait(name) do
    old = Process.whereis(name) || raise "#{inspect(name)} is not running"
    ref = Process.monitor(old)
    Process.exit(old, :kill)
    receive do: ({:DOWN, ^ref, :process, ^old, _} -> :ok)
    eventually(fn -> (pid = Process.whereis(name)) && pid != old && pid end)
  end
end

defmodule Cascode.TestTier do
  @moduledoc false
  # answers inputs that carry "skill" with that skill's name, the way a compiled skill would
  @behaviour Cascode.Tier
  @impl true
  def init(opts, _instance), do: {:ok, Keyword.get(opts, :confidence, 0.9)}
  @impl true
  def decide(%{"skill" => s}, c), do: {:answer, "run:" <> s, c}
  def decide(_, _), do: :abstain
end

defmodule Cascode.TestContext do
  @moduledoc false
  @behaviour Cascode.System2.ContextManager
  @impl true
  def prepare(request, _config), do: %{request | context: [%{"role" => "scratchpad", "text" => "goal: answer"}]}
end
