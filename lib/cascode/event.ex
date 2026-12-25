defmodule Cascode.Event do
  @moduledoc """
  Something that happened in the environment, in the form of a CloudEvent (version 1.0, its JSON format): a map with
  `"specversion"`, `"id"`, `"source"` and `"type"`, and maybe `"time"`, `"subject"`, `"data"` and other attributes.

      Cascode.Event.check(%{"type" => "tick", "source" => "timer"})
      #=> {:ok, %{"specversion" => "1.0", "id" => "...", "type" => "tick", "source" => "timer", "time" => "..."}}

  The levels of a loop decide on `input/1` of an event, which leaves out its `id` and `time`: the same thing happening
  twice is decided alike, and a cache can know it again. `about/1`, what tells this one apart, goes into the ledger with
  the decision.

  One attribute of ours: `"untrusted" => true` says that strangers can write what is in it (`Cascode.System2.Guard`).
  """

  @spec_version "1.0"
  @about ~w(specversion id source type time subject)
  # CloudEvents: an attribute's name is lower-case letters and digits
  @name ~r/\A[a-z0-9]{1,20}\z/

  @doc "A new event of `type` from `source`, with `data` and any other attributes."
  @spec new(String.t(), String.t(), term, map) :: map
  def new(type, source, data \\ nil, more \\ %{}) do
    event = Map.merge(more, %{"type" => type, "source" => source})
    {:ok, event} = check(if data == nil, do: event, else: Map.put(event, "data", data))
    event
  end

  @doc """
  The event, with what it lacks filled in (`specversion`, a new `id`, `time` now), or why it is not one: `source` and `type`
  must be text that is not empty, and every attribute's name lower-case letters and digits.
  """
  @spec check(map) :: {:ok, map} | {:error, String.t()}
  def check(%{} = event) do
    bad = for {name, _} <- event, not (is_binary(name) and name =~ @name), do: inspect(name)

    cond do
      # CloudEvents' form for bytes: the ledger keeps all it gets
      is_map_key(event, "data_base64") ->
        {:error, "data_base64: pictures, sound and files stay out. Send where it is and what was made of it"}

      bad != [] ->
        {:error, "attribute names are lower-case letters and digits, not " <> Enum.join(bad, ", ")}

      not text?(event["source"]) ->
        {:error, "source must be text"}

      not text?(event["type"]) ->
        {:error, "type must be text"}

      Map.get(event, "specversion", @spec_version) != @spec_version ->
        {:error, "specversion must be 1.0"}

      not (is_nil(event["id"]) or text?(event["id"])) ->
        {:error, "id must be text"}

      true ->
        {:ok, Map.merge(%{"specversion" => @spec_version, "id" => id(), "time" => now()}, event)}
    end
  end

  def check(_), do: {:error, "an event is a JSON object"}

  @doc "What the levels decide on: the event without what tells this one apart (`specversion`, `id`, `time`)."
  def input(event), do: Map.drop(event, ~w(specversion id time))

  @doc "What tells this event apart, for the ledger."
  def about(event), do: Map.take(event, @about)

  @doc "A few words that name an event, for a person to read."
  def label(%{"type" => type, "source" => source} = event) do
    subject = if text?(event["subject"]), do: " about #{event["subject"]}", else: ""
    "#{type} from #{source}#{subject}"
  end

  defp text?(value), do: is_binary(value) and value != ""
  defp id, do: 16 |> :crypto.strong_rand_bytes() |> Base.url_encode64(padding: false)
  defp now, do: DateTime.utc_now() |> DateTime.to_iso8601()
end
