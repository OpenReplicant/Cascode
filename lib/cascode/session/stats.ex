defmodule Cascode.Session.Stats do
  @moduledoc """
  How a session is doing, in a few numbers, made from the ledger's lines, so that they are the same after a restart
  (`Cascode.Session.stats/1`):

  - `events`, how many came in each of the last 60 minutes, the oldest first; `last`, when the last one did (ISO 8601);
  - `waiting`, how many wait or are being worked on;
  - `levels`, which level made each of the last `of` decisions, as `%{"rule_match" => 12}`; `of` is at most 200;
  - `dropped`, how many were not decided, by why: `"too old"`, `"replaced"`;
  - `refused`, since the start only, since they are not written down: how many were not taken, as `count`, and the last ten,
    as `last`, newest first, each with `at`, `source` and `why`.

  A person's messages are events here; the environment's own actions are when it senses them.
  """
  @decisions 200

  def new, do: %{minutes: %{}, last: nil, levels: [], dropped: %{}, refused: %{count: 0, last: []}}

  @doc "The numbers after one more line."
  # one that is only noted wakes nobody
  def see(stats, %{"entry" => %{"kind" => "event", "noted" => _}}), do: stats

  def see(stats, %{"at" => at, "entry" => %{"kind" => "event"}}) do
    {:ok, time, _} = DateTime.from_iso8601(at)
    minute = div(DateTime.to_unix(time), 60)
    minutes = stats.minutes |> Map.update(minute, 1, &(&1 + 1)) |> Map.filter(fn {m, _} -> m > minute - 60 end)
    %{stats | minutes: minutes, last: at}
  end

  def see(stats, %{"entry" => %{"kind" => "decision", "tier" => tier}}),
    do: %{stats | levels: Enum.take([tier | stats.levels], @decisions)}

  def see(stats, %{"entry" => %{"kind" => "dropped", "why" => why}}), do: update_in(stats.dropped, &count(&1, why))
  def see(stats, _), do: stats

  def refused(stats, source, why) do
    one = %{
      at: DateTime.utc_now() |> DateTime.to_iso8601(),
      source: source |> to_string() |> String.slice(0, 100),
      why: why
    }

    %{stats | refused: %{count: stats.refused.count + 1, last: Enum.take([one | stats.refused.last], 10)}}
  end

  @doc "The numbers as they are shown."
  def show(stats, waiting) do
    now = div(System.os_time(:second), 60)

    stats
    |> Map.take([:last, :dropped, :refused])
    |> Map.merge(%{
      events: for(minute <- (now - 59)..now, do: Map.get(stats.minutes, minute, 0)),
      waiting: waiting,
      levels: Enum.frequencies(stats.levels),
      of: length(stats.levels)
    })
  end

  defp count(map, key), do: Map.update(map, key, 1, &(&1 + 1))
end
