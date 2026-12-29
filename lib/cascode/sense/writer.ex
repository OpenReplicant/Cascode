defmodule Cascode.Sense.Writer do
  @moduledoc false
  # Writes what a sense told on its board, in order; what cannot be written now waits. A hook of the loop, linked to its session.
  use GenServer
  require Logger
  alias Cascode.Board

  @most 1_000
  @retry 200
  @retry_most 30_000

  def start_link(about), do: GenServer.start_link(__MODULE__, about)

  @impl true
  def init(about), do: {:ok, Map.merge(about, %{out: :queue.new(), wait: nil})}

  @impl true
  def handle_call(:labels, _from, s), do: {:reply, s.labels, s}

  @impl true
  def handle_info({:cascode, %{"input" => %{"subject" => subject}} = said}, s) when is_binary(subject) do
    out = :queue.in({subject, noticed(said, s)}, s.out)
    over? = :queue.len(out) > @most
    if over?, do: Logger.warning("Cascode.Sense: #{s.sense}: the oldest that waited for the board is dropped")
    s = %{s | out: if(over?, do: :queue.drop(out), else: out)}
    if s.wait, do: {:noreply, s}, else: {:noreply, s, {:continue, :go}}
  end

  def handle_info(:go, s), do: {:noreply, s, {:continue, :go}}
  def handle_info(_, s), do: {:noreply, s}

  # `nil`: nobody could tell
  defp noticed(%{"event" => "PostTeach", "answer" => a, "source" => by} = said, s),
    do: node(a["action"], a["confidence"], by, said["decision"], said, s)

  defp noticed(%{"action" => label} = said, s), do: node(label, said["confidence"], said["tier"], said["seq"], said, s)

  defp node(label, sure, by, seq, said, s) do
    cond do
      label in s.labels ->
        props =
          for {k, v} when v != nil <- [sure: sure, by: by, decision: seq],
              into: %{"sense" => s.sense},
              do: {to_string(k), v}

        %{"name" => label, "props" => props, "untrusted" => said["input"]["untrusted"] == true}

      label in [nil, "unknown"] ->
        nil

      true ->
        Logger.warning("Cascode.Sense: #{s.sense}: the level #{by} said something that is none of its labels")
        nil
    end
  end

  @impl true
  def handle_continue(:go, s) do
    with {{:value, {subject, noticed}}, rest} <- :queue.out(s.out) do
      case write(s, subject, noticed) do
        :later ->
          if s.wait == nil, do: Logger.warning("Cascode.Sense: #{s.sense}: its board is away; what was told waits")
          wait = min((s.wait || div(@retry, 2)) * 2, @retry_most)
          Process.send_after(self(), :go, wait)
          {:noreply, %{s | wait: wait}}

        done ->
          with {:error, why} <- done,
               do: Logger.warning("Cascode.Sense: #{s.sense}: its board refused: #{inspect(why)}")

          {:noreply, %{s | out: rest, wait: nil}, {:continue, :go}}
      end
    else
      _ -> {:noreply, %{s | wait: nil}}
    end
  end

  defp write(s, subject, noticed) do
    key = "#{s.sense}:#{subject}"
    %{"nodes" => there} = Board.around(s.board, [subject, "Sensed:" <> key], 0)

    cond do
      not Enum.any?(there, &(&1["id"] == subject)) -> :ok
      noticed -> put(s, subject, key, noticed, there)
      length(there) == 2 -> Board.remove(s.board, "Sensed:" <> key)
      true -> :ok
    end
  catch
    :exit, _ -> :later
  end

  # properties that are not named stay, so what was there before goes first: it may have been sure where this is not
  defp put(s, subject, key, noticed, there) do
    {strange?, node} = Map.pop!(noticed, "untrusted")
    node = Map.merge(node, %{"type" => "Sensed", "key" => key})
    old = Enum.find(there, &(&1["id"] != subject))
    none = if old, do: Map.new(Map.keys(old["props"]) -- Map.keys(node["props"]), &{&1, nil}), else: %{}
    link = %{"source" => subject, "relation" => s.sense, "target" => ["Sensed", key]}
    batch = %{"nodes" => [update_in(node["props"], &Map.merge(none, &1))], "edges" => [link]}
    Board.add(s.board, if(strange?, do: Map.put(batch, "untrusted", true), else: batch))
  end

  @impl true
  def format_status(status),
    do: Map.new(status, fn {k, v} -> {k, if(k in [:state, :message, :log], do: :left_out, else: v)} end)
end
