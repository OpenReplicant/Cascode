defmodule Cascode.Environment.Actions do
  @moduledoc """
  Does what was decided. `Cascode.Environment` starts it beside the session; it follows the ledger, and for each decision
  whose action is a `"tool"` or an `"http"` call in the description it does that. `"reply"` and `"nothing"` need no doing: the
  answer goes back with the turn.

  **At most once.** An action is in the ledger as an entry `action` before it is begun, and as an event `action.done` or
  `action.failed` when it has ended (`subject` is its name, `data` has the `result`: the status of an http call, or the first
  500 characters that a tool returned). After a restart one that was decided and not begun is done, unless it is past the
  age of its event, or five minutes old when that has none; one that was begun and not ended is told as failed and not done
  again, since nobody knows how far it came.

  **The event goes to the levels too** when the environment has a source `"from": "actions"`, so that something can follow
  from what was done. Two things keep it from feeding itself for ever: an event counts the actions that led to it, and past the
  description's `"chain"` (3) it is only written down; and each action has a `"limit"` (30 a minute), past which it
  is not done. The second also holds where the way back leads through the world outside, which no count can follow.

  **A person's yes.** With `"ask": true` it waits as a tool's call does (`Cascode.Session.answer/4`), and also without it when System 2 chose the action
  after it had read text from strangers (`Cascode.System2.Guard`). No answer in time is a no.

  What an action sends is written in the description. A value `{"field": "data.host"}` in `"arguments"` or `"body"` is taken from the event,
  as it was kept. The address and the method cannot be, a key is read from its environment variable when it is used,
  and a redirect is not followed.
  """
  use GenServer
  require Logger
  alias Cascode.{Condition, Environment, HTTP, Ledger, Session}
  alias Cascode.System2.Guard

  @late 300_000
  @result 500

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts)

  @impl true
  def init(opts) do
    # an action that crashes is told as failed, and this goes on
    Process.flag(:trap_exit, true)

    s = %{
      session: Cascode.Options.fetch!(opts, :session),
      env: Cascode.Options.fetch!(opts, :env),
      tools: Map.new(opts[:tools] || [], &{&1.name, &1.run}),
      wait: opts[:wait] || @late,
      # the ledger was read up to here at the start; what follows it is told
      last: 0,
      counts: %{},
      tasks: %{}
    }

    {:ok, s, {:continue, :begin}}
  end

  @impl true
  def handle_continue(:begin, s) do
    ledger = Session.loop(s.session).ledger
    # followed first, so that none falls between the two
    :ok = Ledger.follow(ledger)
    s = Map.put(s, :ledger, ledger)
    lines = Ledger.read(ledger.path)

    begun = for %{"entry" => %{"kind" => "action", "after" => seq}} <- lines, into: MapSet.new(), do: seq
    ended = for %{"entry" => %{"kind" => "event", "after" => seq}} <- lines, into: MapSet.new(), do: seq

    s =
      Enum.reduce(lines, s, fn
        %{"seq" => seq, "at" => at, "entry" => %{"kind" => "decision", "event" => _} = e}, s ->
          cond do
            does(s, e) == nil or seq in ended -> s
            seq in begun -> tell(s, seq, e["action"], false, "stopped in the middle; not known how far it came")
            late?(s, e, at) -> tell(s, seq, e["action"], false, "too late: it was decided before a restart")
            true -> start(s, seq, e)
          end

        _, s ->
          s
      end)

    {:noreply, %{s | last: length(lines)}}
  end

  defp late?(s, decision, at) do
    {:ok, at, _} = DateTime.from_iso8601(at)
    source = Ledger.fetch(s.ledger, decision["event"])["event"]["source"]

    DateTime.diff(DateTime.utc_now(), at, :millisecond) >
      (Session.settings(s.session)["senses"][source]["age_ms"] || @late)
  end

  @impl true
  def handle_info({Ledger, %{"seq" => seq, "entry" => %{"kind" => "decision", "event" => _} = e}}, s) when seq > s.last,
    do: {:noreply, if(does(s, e), do: start(s, seq, e), else: s)}

  def handle_info({ref, {ok?, result}}, s) when is_map_key(s.tasks, ref) do
    Process.demonitor(ref, [:flush])
    {{seq, name, _}, s} = pop_in(s.tasks[ref])
    {:noreply, tell(s, seq, name, ok?, result)}
  end

  def handle_info({:DOWN, ref, _, _, _}, s) when is_map_key(s.tasks, ref) do
    {{seq, name, _}, s} = pop_in(s.tasks[ref])
    {:noreply, tell(s, seq, name, false, "it crashed")}
  end

  # a task that ended is told of by its monitor
  def handle_info(_, s), do: {:noreply, s}

  @impl true
  def terminate(_, s), do: for({_, {_, _, pid}} <- s.tasks, do: Process.exit(pid, :kill))

  # what is to be done of a decision, if anything
  defp does(s, %{"action" => name}) when is_binary(name) do
    case Environment.action(s.env, name) do
      %{"do" => what} = a when what in ~w(tool http) -> a
      _ -> nil
    end
  end

  defp does(_, _), do: nil

  defp start(s, seq, %{"action" => name} = decision) do
    action = does(s, decision)
    %{"count" => most, "ms" => ms} = action["limit"]
    now = System.monotonic_time(:millisecond)
    recent = for at <- s.counts[name] || [], now - at < ms, do: at

    if length(recent) >= most do
      tell(s, seq, name, false, "past its limit of #{most} in #{ms / 1000} s")
    else
      {session, ledger, tools, wait} = {s.session, s.ledger, s.tools, s.wait}

      task =
        Task.async(fn ->
          sends = fill(action["arguments"] || action["body"] || %{}, Ledger.fetch(ledger, decision["event"])["event"])

          about =
            if action["do"] == "http",
              do:
                Map.merge(
                  %{"to" => "#{action["method"]} #{action["url"]}"},
                  if(sends == %{}, do: %{}, else: %{"body" => sends})
                ),
              else: sends

          # what a model chose after it had read strangers' text is for a person to say
          names = Guard.names(decision)
          asked = %{"arguments" => about, "decision" => seq}
          asked = if names == [], do: asked, else: Map.put(asked, "untrusted", names)

          with :ok <-
                 if(action["ask"] || names != [],
                   do: GenServer.call(session, {:ask, asked, name, wait}, :infinity),
                   else: :ok
                 ) do
            {:ok, _, _} = Ledger.append(ledger, %{"kind" => "action", "action" => name, "after" => seq})
            act(action, sends, tools)
          else
            {:block, why} -> {false, why}
          end
        end)

      %{s | counts: Map.put(s.counts, name, [now | recent]), tasks: Map.put(s.tasks, task.ref, {seq, name, task.pid})}
    end
  end

  defp act(%{"do" => "tool", "tool" => name}, arguments, tools) do
    case tools[name].(arguments) do
      {:ok, text} -> {true, short(text)}
      {:error, text} -> {false, short(text)}
      _ -> {false, "the tool returned neither {:ok, text} nor {:error, text}"}
    end
  rescue
    # what it raised may hold what it was given
    e -> {false, "the tool raised #{inspect(e.__struct__)}"}
  end

  defp act(%{"do" => "http"} = a, body, _) do
    key = if a["key"], do: [{"authorization", "Bearer " <> System.get_env(a["key"], "")}], else: []

    {headers, body} =
      if a["method"] == "GET",
        do: {key, ""},
        else: {[{"content-type", "application/json"} | key], Cascode.JSON.encode!(body)}

    case HTTP.ask(a["method"], a["url"], headers, body, timeout: a["timeout_ms"], most: 1) do
      {:ok, status, _, _} -> {status in 200..299, to_string(status)}
      {:error, why} -> {false, HTTP.why(why)}
    end
  end

  defp short(text) when is_binary(text), do: Cascode.Source.text(text, @result)
  defp short(other), do: other |> inspect() |> short()

  @doc "A value of the description with each `{\"field\": path}` in it replaced by what the event has there; `nil` when it has nothing."
  def fill(%{"field" => path} = one, event) when map_size(one) == 1 and is_binary(path) do
    with :missing <- Condition.lookup(event, path), do: nil
  end

  def fill(%{} = map, event), do: Map.new(map, fn {k, v} -> {k, fill(v, event)} end)
  def fill(list, event) when is_list(list), do: Enum.map(list, &fill(&1, event))
  def fill(value, _), do: value

  defp tell(s, seq, name, ok?, result) do
    if not ok?, do: Logger.warning("environment #{s.env.name}: #{name}, after decision #{seq}: #{result}")
    :ok = Session.acted(s.session, Environment.acted(s.env, name, ok?, result), seq)
    s
  end
end
