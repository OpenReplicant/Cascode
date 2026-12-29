defmodule Cascode.Board.Outbox do
  @moduledoc false
  # Hands a board's events to one session, in order, so that a session that is slow or away does not hold the board up. What waits is in
  # memory: at most @most, the oldest go first.
  use GenServer
  require Logger
  alias Cascode.Event.Filter
  alias Cascode.Session

  @most 1_000
  @retry 200
  @retry_most 30_000

  def start_link(session), do: GenServer.start_link(__MODULE__, session)
  def send(outbox, events), do: GenServer.cast(outbox, {:send, events})

  @impl true
  def init({session, %{} = filter}), do: {:ok, %{session: session, filter: filter, out: :queue.new(), wait: nil}}
  def init(session), do: {:ok, %{session: session, filter: nil, out: :queue.new(), wait: nil}}

  @impl true
  def handle_cast({:send, events}, s) do
    events = if s.filter, do: Enum.filter(events, &Filter.matches?(s.filter, &1)), else: events
    out = Enum.reduce(events, s.out, &:queue.in/2)
    over = :queue.len(out) - @most
    if over > 0, do: Logger.warning("Cascode.Board: #{over} events that waited for a session are dropped")
    out = if over > 0, do: elem(:queue.split(over, out), 1), else: out
    s = %{s | out: out}
    if s.wait, do: {:noreply, s}, else: {:noreply, s, {:continue, :go}}
  end

  @impl true
  def handle_continue(:go, s) do
    with {{:value, event}, rest} <- :queue.out(s.out) do
      case offer(s.session, event) do
        :later ->
          if s.wait == nil, do: Logger.warning("Cascode.Board: a session takes no events now; they are offered again")
          wait = min((s.wait || div(@retry, 2)) * 2, @retry_most)
          Process.send_after(self(), :go, wait)
          {:noreply, %{s | wait: wait}}

        done ->
          with {:no, why} <- done, do: Logger.warning("Cascode.Board: a session refused #{event["type"]}: #{why}")
          {:noreply, %{s | out: rest, wait: nil}, {:continue, :go}}
      end
    else
      _ -> {:noreply, %{s | wait: nil}}
    end
  end

  @impl true
  def handle_info(:go, s), do: {:noreply, s, {:continue, :go}}
  def handle_info(_, s), do: {:noreply, s}

  @impl true
  def format_status(status),
    do: Map.new(status, fn {k, v} -> {k, if(k in [:state, :message, :log], do: :left_out, else: v)} end)

  # one that does not fit will not fit later either
  defp offer(session, event) do
    case Session.event(session, event) do
      {:ok, _} -> :ok
      {:error, {_, _}} -> :later
      {:error, why} -> {:no, why}
    end
  catch
    :exit, _ -> :later
  end
end
