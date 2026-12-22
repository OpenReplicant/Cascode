defmodule Cascode.FakeGraph do
  @moduledoc false
  # a small graph for the picture of now: `things` by the word that names each, `links` by id. What each call was goes to
  # `test`; `trouble` is an agent that holds what happens in place of an answer. The stream of changes answers when the
  # test sends `{:changes, changes}` to the process that `{:stream, pid}` named
  @behaviour Cascode.Now.Graph

  @impl true
  def named(opts, text) do
    send(opts[:test], {:named, text})

    with :ok <- trouble(opts) do
      words = text |> String.downcase() |> String.split(~r/[^\w#-]+/u, trim: true)
      {:ok, for({word, thing} <- opts[:things], word in words, do: Map.delete(thing, :title))}
    end
  end

  @impl true
  def links(opts, id), do: {:ok, for({to, spread} <- (opts[:linked] || %{})[id] || [], do: {thing(opts, to), spread})}

  @impl true
  def things(opts, ids), do: {:ok, for(id <- ids, do: thing(opts, id))}

  @impl true
  def view(opts, id, _max) do
    send(opts[:test], {:view, id})
    t = thing(opts, id)
    with :ok <- trouble(opts), do: {:ok, "**#{t.name}** (#{t.type})\n- all of #{t.name} (from a private place)"}
  end

  @impl true
  def boards(_opts), do: {:ok, %{"projects" => "b1", "talk" => "b2"}}

  @impl true
  def changes(_opts, nil, _ms), do: {:ok, [], "1"}

  def changes(opts, cursor, _ms) do
    send(opts[:test], {:stream, self()})
    receive do: ({:changes, changes} -> {:ok, changes, cursor})
  end

  def thing(opts, id), do: Enum.find_value(opts[:things], fn {_, t} -> t.id == id && t end)

  defp trouble(opts) do
    case opts[:trouble] && Agent.get(opts[:trouble], & &1) do
      nil -> :ok
      :hang -> Process.sleep(:infinity)
      :crash -> raise "no"
      error -> error
    end
  end
end
