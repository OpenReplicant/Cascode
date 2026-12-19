defmodule Cascode.System2.Scripted do
  @moduledoc """
  A scripted backend for offline tests: `reply:` is the map to answer with, or a function of the request that
  returns one. It never sees labels or expected answers; a test scripts what System 2 would say.
  """
  @behaviour Cascode.System2.Backend
  @impl true
  def run(request, opts) do
    case Keyword.fetch!(opts, :reply) do
      f when is_function(f, 1) -> {:ok, f.(request)}
      %{} = reply -> {:ok, reply}
    end
  end
end
