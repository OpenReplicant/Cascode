defmodule Cascode.Handoff do
  @moduledoc """
  Work that is given away without waiting for it. A quick agent stays with what is going on, hands what is hard or long to another one, and hears later, as an event, what came of it.

  `delegate`, the tool of System 2, gives a sub-agent a task and waits for its report. Here each helper is an environment of its own (`Cascode.Environment`), with its own model, tools, caps and
  ledger, and works while the one that asked goes on.

      {:ok, handoff} = Cascode.Handoff.start_link(
        to: %{"writer" => %{session: Cascode.Environment.session("writer"), about: "writes and tests a new piece"}},
        back: Cascode.Environment.session("desk"))

      {:ok, 1} = Cascode.Handoff.give(handoff, "writer", "A slow bass that wobbles.", "wobble bass")
      Cascode.Handoff.overview(handoff)      #=> "task 1, wobble bass: working (writer, 12 s)"

  The last one is what it is about, in a word or two. The same thing is not given away again in other words while it is under way: small models do that, also when they are told what is being done.
  Two are the same when all the words of one are in the other.

  **Who asked keeps the overview**, over what is under way and what came of the last ones. `overview/1` has a line for each task, to be put into what a model is told; `look/2` opens one: what was asked,
  what the helper has done so far, and its report. `tasks/1` gives the same as data. A task is `:working`, then `:completed` or `:failed`.

  **A report is not taken at its word.** When a helper says that it is done, its steps are looked at: where the last call of a tool was refused, something was not done, whatever the report says. The
  helper is told so and asked again (`:again`, once); after that the task is `:failed`. A helper may have a `:check` of its own beside `:session` and `:about`: a function that gets the task, with `:report`,
  and returns `:ok` or `{:error, what_is_missing}`.

  `tools/3` are the same for a model, for the `:tools` of the environment that hands over: `hand_over`, and `tasks`, for all of them or one by its number. Both sides name it as a source from `"post"`:

  | event | goes to | data |
  | --- | --- | --- |
  | `task` | the helper | `text`: what it is about, and the task |
  | `report` | who asked | `n`, `from`, `task`, `text`, and `ok`: whether it got to an answer |

  Who asked sees nothing of how the work was done, and the helper sees nothing but the task. What a helper is told leaves this machine when its model does, so the tool is for tasks that are not private
  (`:for`, `[:open]` unless given). A report made from strangers' text is theirs as well: say `untrusted` of the source `helpers` when a helper reads the web.

  Options: `:to` and `:back` (required), `:source` (`"helpers"`, the name of the source at `:back`), `:task_source` (`"tasks"`, that at the helpers), `:most` (2, how many tasks one helper may have at
  a time), `:chars` (6,000, the most of a task and of a report), `:keep` (12, how many ended tasks are remembered), `:again` (1), `:name`. What is under way when this process ends is not reported.
  """
  use GenServer
  alias Cascode.Session

  def start_link(opts) do
    {name, opts} = Keyword.split(opts, [:name])
    GenServer.start_link(__MODULE__, opts, name)
  end

  @doc "Hands `task` to a helper: `{:ok, n}` at once, or `{:error, why}` in words for whoever asked."
  @spec give(GenServer.server(), String.t(), String.t(), String.t() | nil) :: {:ok, pos_integer} | {:error, String.t()}
  def give(handoff, to, task, about \\ nil) when is_binary(task), do: GenServer.call(handoff, {:give, to, task, about})

  @doc "The tasks, what is under way first, then what has ended, the newest first in both."
  @spec tasks(GenServer.server()) :: [map]
  def tasks(handoff), do: handoff |> GenServer.call(:tasks) |> Enum.map(&Map.drop(&1, [:turn, :session]))

  @doc "A line for each task, or `nil` when there are none."
  @spec overview(GenServer.server()) :: String.t() | nil
  def overview(handoff) do
    case tasks(handoff) do
      [] -> nil
      tasks -> Enum.map_join(tasks, "\n", &line/1)
    end
  end

  @doc "Task `n` in words: what was asked, what the helper has done so far, and its report."
  @spec look(GenServer.server(), pos_integer) :: {:ok, String.t()} | {:error, String.t()}
  def look(handoff, n) do
    case Enum.find(GenServer.call(handoff, :tasks), &(&1.n == n)) do
      nil ->
        {:error, "There is no task #{n}, or it was long ago."}

      t ->
        did = for s <- steps(t), do: "- #{s.name}: #{s.state}#{if s.out, do: ", " <> short(s.out, 200)}"
        did = if did != [], do: "Done so far:\n" <> Enum.join(did, "\n")

        {:ok,
         [line(t), "Asked: " <> t.task, did, t.report && "Report: " <> t.report] |> Enum.filter(& &1) |> Enum.join("\n")}
    end
  end

  # the helper has the steps; one that is gone has none to show
  defp steps(%{turn: nil}), do: []

  defp steps(t) do
    t.session |> Session.view() |> Map.fetch!(:turns) |> Enum.find(&(&1.id == t.turn)) |> did()
  catch
    :exit, _ -> []
  end

  defp did(turn), do: for(s <- (turn && turn.steps) || [], s.kind in [:tool, :agent], do: s)

  defp line(t) do
    took = DateTime.diff(t.ended || DateTime.utc_now(), t.since)
    "task #{t.n}, #{if t.about in [nil, ""], do: short(t.task, 60), else: t.about}: #{t.state} (#{t.to}, #{took} s)"
  end

  defp short(text, most) do
    text = text |> to_string() |> String.replace(~r/\s+/, " ")
    if String.length(text) > most, do: String.slice(text, 0, most) <> "...", else: text
  end

  @doc "The tools `hand_over` and `tasks` for a model, entries of System 2's `:catalog`. `handoff` has to be a name when they are made before the process."
  def tools(handoff, to, opts \\ []) do
    opts = Cascode.Options.validate!(opts, for: [:open])
    [hand_over(handoff, to, opts), look_tool(handoff, opts)]
  end

  defp look_tool(handoff, opts) do
    %{
      name: "tasks",
      description:
        "The tasks you gave to helpers and how each stands. With `n`, one of them: what was asked, what was done so far, and the report.",
      parameters: %{"type" => "object", "properties" => %{"n" => %{"type" => "integer"}}},
      for: opts[:for],
      run: fn
        %{"n" => n} when is_integer(n) -> look(handoff, n)
        _ -> {:ok, overview(handoff) || "There are none."}
      end
    }
  end

  defp hand_over(handoff, to, opts) do
    names = to |> Map.keys() |> Enum.sort()

    %{
      name: "hand_over",
      description:
        "Give a task to a helper and go on with something else. It sees only the task, so say all that it needs. Its report comes later by itself. Helpers: " <>
          Enum.map_join(names, "; ", &"#{&1}: #{to[&1].about}"),
      parameters: %{
        "type" => "object",
        "properties" => %{
          "to" => %{"type" => "string", "enum" => names},
          "about" => %{"type" => "string", "description" => "what it is about, in one or two words"},
          "task" => %{"type" => "string"}
        },
        "required" => ["to", "about", "task"]
      },
      for: opts[:for],
      run: fn
        %{"to" => name, "about" => about, "task" => task} when is_binary(task) and is_binary(about) ->
          with {:ok, n} <- give(handoff, name, task, about),
               do: {:ok, "#{name} works on it (task #{n}). The report comes later; do not wait for it."}

        _ ->
          {:error, "It takes `to`, one of #{Enum.join(names, ", ")}, `about`, a word or two, and `task`, a text."}
      end
    }
  end

  @impl true
  def init(opts) do
    opts =
      Cascode.Options.validate!(opts, [
        :to,
        :back,
        source: "helpers",
        task_source: "tasks",
        most: 2,
        chars: 6_000,
        keep: 12,
        again: 1
      ])

    s =
      Map.new(opts)
      |> Map.merge(%{
        to: Cascode.Options.fetch!(opts, :to),
        back: Cascode.Options.fetch!(opts, :back),
        n: 0,
        open: %{},
        ended: []
      })

    {:ok, s}
  end

  @impl true
  def handle_call(:tasks, _, s) do
    {:reply, (s.open |> Map.values() |> Enum.sort_by(& &1.n, :desc)) ++ s.ended, s}
  end

  def handle_call({:give, name, task, about}, _, s) do
    task = task |> String.trim() |> String.slice(0, s.chars)
    under_way = for {_, o} <- s.open, o.to == name, do: o
    same = Enum.find(under_way, &(&1.task == task or same?(&1.about, about)))

    cond do
      not is_map_key(s.to, name) ->
        {:reply, {:error, "There is no helper #{name}; there are #{s.to |> Map.keys() |> Enum.join(", ")}."}, s}

      task == "" ->
        {:reply, {:error, "The task is empty."}, s}

      same ->
        {:reply, {:error, "#{name} already works on that (task #{same.n}). Its report comes later."}, s}

      length(under_way) >= s.most ->
        {:reply, {:error, "#{name} already has #{s.most} tasks. Wait for a report."}, s}

      true ->
        begin(s, name, task, about)
    end
  end

  defp same?(a, b) do
    {a, b} = {words(a), words(b)}
    a != [] and b != [] and (a -- b == [] or b -- a == [])
  end

  defp words(nil), do: []
  defp words(about), do: about |> String.downcase() |> String.split(~r/[^\p{L}\p{N}]+/u, trim: true) |> Enum.uniq()

  defp begin(s, name, task, about) do
    {here, n} = {self(), s.n + 1}
    asked = %{n: n, to: name, about: about, task: task}

    # its own process, so that a helper that fails says so and takes nothing with it
    {_, ref} = spawn_monitor(fn -> exit(work(s, here, asked, whole(asked), s.again)) end)

    one = %{
      n: n,
      to: name,
      about: about,
      task: task,
      state: :working,
      since: DateTime.utc_now(),
      ended: nil,
      report: nil,
      turn: nil,
      session: s.to[name].session
    }

    {:reply, {:ok, n}, %{s | n: n, open: Map.put(s.open, ref, one)}}
  end

  defp work(s, here, asked, text, again) do
    helper = s.to[asked.to]
    event = %{"type" => "task", "source" => s.task_source, "data" => %{"text" => text}}

    case Session.event(helper.session, event, posted: true) do
      {:ok, id} ->
        send(here, {:turn, asked.n, id})
        turn = Session.await(helper.session, id)

        case held(helper, asked, turn) do
          :ok -> {:came, turn}
          {:error, why} when again > 0 -> work(s, here, asked, once_more(whole(asked), turn.reply, why), again - 1)
          {:error, why} -> {:missing, turn.reply, why}
        end

      {:error, {_, why}} ->
        {:refused, why}

      {:error, why} ->
        {:refused, why}
    end
  end

  # small models leave out of the task what they have just named it
  defp whole(%{about: about, task: task}) when about in [nil, ""], do: task
  defp whole(%{about: about, task: task}), do: "#{about}: #{task}"

  defp once_more(task, said, why),
    do: "#{task}\n\nYou were at this before and said: #{said}\nBut it is not done: #{why}\nDo what is missing."

  # the last call of each tool says how it ended; one that came to no answer has failed anyway
  defp held(helper, asked, %{state: :answered, reply: reply} = turn) when is_binary(reply) do
    last = turn |> did() |> Map.new(&{&1.name, &1})

    case for {name, %{state: :failed, out: out}} <- last, do: "#{name} was refused: #{short(out, 300)}" do
      [] -> if check = helper[:check], do: check.(Map.put(asked, :report, reply)), else: :ok
      refused -> {:error, Enum.join(refused, "; ")}
    end
  end

  defp held(_, _, _), do: :ok

  @impl true
  def handle_info({:DOWN, ref, :process, _, came}, s) when is_map_key(s.open, ref) do
    {one, open} = Map.pop(s.open, ref)
    {ok, text} = said(came)
    text = String.slice(text, 0, s.chars)
    data = %{"n" => one.n, "from" => one.to, "task" => one.task, "text" => text, "ok" => ok}
    one = %{one | state: if(ok, do: :completed, else: :failed), ended: DateTime.utc_now(), report: text}

    # who asked may be gone, or have the source off: then nobody wants to know
    try do
      Session.event(s.back, %{"type" => "report", "source" => s.source, "data" => data}, posted: true)
    catch
      :exit, _ -> :ok
    end

    {:noreply, %{s | open: open, ended: Enum.take([one | s.ended], s.keep)}}
  end

  def handle_info({:turn, n, id}, s) do
    {:noreply, %{s | open: Map.new(s.open, fn {ref, t} -> {ref, if(t.n == n, do: %{t | turn: id}, else: t)} end)}}
  end

  def handle_info(_, s), do: {:noreply, s}

  defp said({:missing, reply, why}), do: {false, "It is not done: #{why}. The helper said: #{reply}"}
  defp said({:came, %{state: :answered, reply: reply}}) when is_binary(reply) and reply != "", do: {true, reply}
  defp said({:came, %{} = turn}), do: {false, "It came to no answer: #{turn[:why] || turn[:state]}."}
  defp said({:came, nil}), do: {false, "It was forgotten."}
  defp said({:refused, why}), do: {false, "It was not taken: #{why}."}
  defp said(_), do: {false, "The helper stopped."}
end
