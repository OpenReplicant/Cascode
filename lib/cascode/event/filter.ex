defmodule Cascode.Event.Filter do
  @moduledoc """
  Which events something wants: the six filter dialects that every implementation of the CloudEvents Subscriptions API
  must support (version 0.1-wip, `subscriptions/spec.md` at commit `4e83ab3` of github.com/cloudevents/spec, section
  3.2.4), in their JSON form.

      %{"exact" => %{"source" => "monitor", "type" => "alert"}}
      %{"prefix" => %{"type" => "com.example."}}
      %{"suffix" => %{"type" => ".created"}}
      %{"all" => [filter, ...]}, %{"any" => [filter, ...]}, %{"not" => filter}

  An attribute the event does not have matches nothing. `[filter, ...]` alone is all of them, as a subscription's
  `filters` are. The optional `sql` dialect is not here.
  """

  @doc "The filter, or why it is not one."
  @spec check(term) :: {:ok, term} | {:error, String.t()}
  def check(filter) do
    case why(filter) do
      nil -> {:ok, filter}
      why -> {:error, why}
    end
  end

  defp why(filters) when is_list(filters) and filters != [], do: Enum.find_value(filters, &why/1)

  defp why(%{} = filter) when map_size(filter) == 1 do
    case Enum.at(filter, 0) do
      {dialect, %{} = attrs} when dialect in ~w(exact prefix suffix) and map_size(attrs) > 0 ->
        bad = for {k, v} <- attrs, not (text?(k) and text?(v)), do: k
        if bad == [], do: nil, else: "#{dialect} takes attribute names and text that are not empty"

      {dialect, list} when dialect in ~w(all any) and is_list(list) and list != [] ->
        Enum.find_value(list, &why/1)

      {"not", filter} ->
        why(filter)

      {dialect, _} ->
        "#{inspect(dialect)}: the dialects are exact, prefix, suffix, all, any and not, each in its form"
    end
  end

  defp why(_), do: "a filter is a JSON object with one dialect, or a list of them"

  @doc "Whether `event` (a map of its attributes) is one the filter wants. `nil` wants all."
  @spec matches?(term, map) :: boolean
  def matches?(nil, _event), do: true
  def matches?(filters, event) when is_list(filters), do: Enum.all?(filters, &matches?(&1, event))
  def matches?(%{"exact" => attrs}, event), do: each(attrs, event, &==/2)
  def matches?(%{"prefix" => attrs}, event), do: each(attrs, event, &String.starts_with?/2)
  def matches?(%{"suffix" => attrs}, event), do: each(attrs, event, &String.ends_with?/2)
  def matches?(%{"all" => list}, event), do: Enum.all?(list, &matches?(&1, event))
  def matches?(%{"any" => list}, event), do: Enum.any?(list, &matches?(&1, event))
  def matches?(%{"not" => filter}, event), do: not matches?(filter, event)

  defp each(attrs, event, test),
    do: Enum.all?(attrs, fn {k, v} -> is_binary(event[k]) and test.(event[k], v) end)

  defp text?(value), do: is_binary(value) and value != ""
end
