defmodule Cascode.Source do
  @moduledoc """
  What the sources that look at something now and then share. A source is any process that calls `Cascode.Session.event/3`;
  these are `Cascode.Source.Timer`, `Cascode.Source.Graph`, `Cascode.Source.Files` and `Cascode.Source.Web`.
  """
  require Logger
  alias Cascode.Session

  @doc "Whether the session is there and takes events from `source` now, so that there is a use in looking."
  def on?(session, source) do
    Session.on?(session, source)
  catch
    :exit, _ -> false
  end

  @doc """
  Sends an event. `:ok` when it was taken, or never will be (it does not fit, which is logged); `:later` when the session
  is not there, the source is off or past its limit, so that the same is to be told again. With `untrusted: true` the event says that what is in it
  is by strangers (`Cascode.System2.Guard`).
  """
  def tell(session, event, opts \\ []) do
    event = if opts[:untrusted], do: Map.put(event, "untrusted", true), else: event

    case Session.event(session, event, opts) do
      {:ok, _} ->
        :ok

      {:error, {_, _}} ->
        :later

      {:error, why} ->
        Logger.warning("an event of #{event["source"]} was not taken: #{why}")
        :ok
    end
  catch
    :exit, _ -> :later
  end

  @doc "A text of at most `most` characters, with nothing in it that is not UTF-8."
  def text(bytes, most), do: bytes |> String.replace_invalid() |> String.slice(0, most)
end
