defmodule Cascode.Handoff do
  @moduledoc """
  Work that is given away without waiting for it. A quick agent stays with what is going on, hands what is hard or long to another one, and hears later, as an event, what came of it.

  `delegate`, the tool of System 2, gives a sub-agent a task and waits for its report. Here each helper is an environment of its own (`Cascode.Environment`), with its own model, tools, caps and
  ledger, and works while the one that asked goes on.

      {:ok, handoff} = Cascode.Handoff.start_link(
        to: %{"writer" => %{session: Cascode.Environment.session("writer"), about: "writes and tests a new piece"}},
        back: Cascode.Environment.session("desk"))

      {:ok, 1} = Cascode.Handoff.give(handoff, "writer", "A slow bass that wobbles.")
      Cascode.Handoff.open(handoff)      #=> [%{n: 1, to: "writer", task: "A slow bass that wobbles.", since: ~U[...]}]

  `tool/1` is the same for a model, for the `:tools` of the environment that hands over. Both sides name it as a source from `"post"`:

  | event | goes to | data |
  | --- | --- | --- |
  | `task` | the helper | `text` |
  | `report` | who asked | `n`, `from`, `task`, `text`, and `ok`: whether it got to an answer |

  Who asked sees nothing of how the work was done, and the helper sees nothing but the task. What a helper is told leaves this machine when its model does, so the tool is for tasks that are not private
  (`:for`, `[:open]` unless given). A report made from strangers' text is theirs as well: say `untrusted` of the source `helpers` when a helper reads the web.

  Options: `:to` and `:back` (required), `:source` (`"helpers"`, the name of the source at `:back`), `:task_source` (`"tasks"`, that at the helpers), `:most` (2, how many tasks one helper may have at
  a time), `:chars` (6,000, the most of a task and of a report), `:name`. What is under way when this process ends is not reported.
  """
  use GenServer
  alias Cascode.Session

  def start_link(opts) do
    {name, opts} = Keyword.split(opts, [:name])
    GenServer.start_link(__MODULE__, opts, name)
  end

  @doc "Hands `task` to a helper: `{:ok, n}` at once, or `{:error, why}` in words for whoever asked."
  @spec give(GenServer.server(), String.t(), String.t()) :: {:ok, pos_integer} | {:error, String.t()}
  def give(handoff, to, task) when is_binary(task), do: GenServer.call(handoff, {:give, to, task})

  @doc "What is under way, oldest first."
  def open(handoff), do: GenServer.call(handoff, :open)

  @doc "The tool `hand_over` for a model, an entry of System 2's `:catalog`. `handoff` has to be a name when the tool is made before the process."
  def tool(handoff, to, opts \\ []) do
    opts = Cascode.Options.validate!(opts, for: [:open])
    names = to |> Map.keys() |> Enum.sort()

    %{
      name: "hand_over",
      description:
        "Give a task to a helper and go on with something else. It sees only the task, so say all that it needs. Its report comes later by itself. Helpers: " <>
          Enum.map_join(names, "; ", &"#{&1}: #{to[&1].about}"),
      parameters: %{
        "type" => "object",
        "properties" => %{"to" => %{"type" => "string", "enum" => names}, "task" => %{"type" => "string"}},
        "required" => ["to", "task"]
      },
      for: opts[:for],
      run: fn
        %{"to" => name, "task" => task} when is_binary(task) ->
          with {:ok, n} <- give(handoff, name, task),
               do: {:ok, "#{name} works on it (task #{n}). The report comes later; do not wait for it."}

        _ ->
          {:error, "It takes `to`, one of #{Enum.join(names, ", ")}, and `task`, a text."}
      end
    }
  end

  @impl true
  def init(opts) do
    opts = Cascode.Options.validate!(opts, [:to, :back, source: "helpers", task_source: "tasks", most: 2, chars: 6_000])

    s =
      Map.new(opts)
      |> Map.merge(%{to: Cascode.Options.fetch!(opts, :to), back: Cascode.Options.fetch!(opts, :back), n: 0, open: %{}})

    {:ok, s}
  end

  @impl true
  def handle_call(:open, _, s) do
    {:reply, s.open |> Map.values() |> Enum.sort_by(& &1.n), s}
  end

  def handle_call({:give, name, task}, _, s) do
    task = task |> String.trim() |> String.slice(0, s.chars)
    under_way = for {_, o} <- s.open, o.to == name, do: o.task

    cond do
      not is_map_key(s.to, name) ->
        {:reply, {:error, "There is no helper #{name}; there are #{s.to |> Map.keys() |> Enum.join(", ")}."}, s}

      task == "" ->
        {:reply, {:error, "The task is empty."}, s}

      task in under_way ->
        {:reply, {:error, "#{name} already works on this very task."}, s}

      length(under_way) >= s.most ->
        {:reply, {:error, "#{name} already has #{s.most} tasks. Wait for a report."}, s}

      true ->
        begin(s, name, task)
    end
  end

  defp begin(s, name, task) do
    event = %{"type" => "task", "source" => s.task_source, "data" => %{"text" => task}}
    helper = s.to[name].session

    # its own process, so that a helper that fails says so and takes nothing with it
    {_, ref} =
      spawn_monitor(fn ->
        exit(
          case Session.event(helper, event, posted: true) do
            {:ok, id} -> {:came, Session.await(helper, id)}
            {:error, {_, why}} -> {:refused, why}
            {:error, why} -> {:refused, why}
          end
        )
      end)

    one = %{n: s.n + 1, to: name, task: task, since: DateTime.utc_now()}
    {:reply, {:ok, one.n}, %{s | n: one.n, open: Map.put(s.open, ref, one)}}
  end

  @impl true
  def handle_info({:DOWN, ref, :process, _, came}, s) when is_map_key(s.open, ref) do
    {one, open} = Map.pop(s.open, ref)
    {ok, text} = said(came)
    data = %{"n" => one.n, "from" => one.to, "task" => one.task, "text" => String.slice(text, 0, s.chars), "ok" => ok}

    # who asked may be gone, or have the source off: then nobody wants to know
    try do
      Session.event(s.back, %{"type" => "report", "source" => s.source, "data" => data}, posted: true)
    catch
      :exit, _ -> :ok
    end

    {:noreply, %{s | open: open}}
  end

  def handle_info(_, s), do: {:noreply, s}

  defp said({:came, %{state: :answered, reply: reply}}) when is_binary(reply) and reply != "", do: {true, reply}
  defp said({:came, %{} = turn}), do: {false, "It came to no answer: #{turn[:why] || turn[:state]}."}
  defp said({:came, nil}), do: {false, "It was forgotten."}
  defp said({:refused, why}), do: {false, "It was not taken: #{why}."}
  defp said(_), do: {false, "The helper stopped."}
end
