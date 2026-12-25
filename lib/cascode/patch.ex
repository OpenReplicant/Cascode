defmodule Cascode.Patch do
  @moduledoc """
  JSON Patch (RFC 6902): a change to a JSON value as a list of small steps, each at a JSON Pointer (RFC 6901).

      Cascode.Patch.apply(%{"rules" => []}, [%{"op" => "add", "path" => "/rules/-", "value" => %{"action" => "ship"}}])

  All of it is done or none of it.
  """

  @type op :: map

  @spec apply(term, [op]) :: {:ok, term} | {:error, String.t()}
  def apply(value, ops) when is_list(ops) do
    ops
    |> Enum.with_index(1)
    |> Enum.reduce_while({:ok, value}, fn {op, i}, {:ok, value} ->
      case step(value, op) do
        {:ok, value} -> {:cont, {:ok, value}}
        {:error, why} -> {:halt, {:error, "step #{i}: #{why}"}}
      end
    end)
  end

  def apply(_, _), do: {:error, "a patch is a list of steps"}

  defp step(value, %{"op" => "add", "path" => path, "value" => new}), do: at(value, path, &add(&1, &2, new))
  defp step(value, %{"op" => "remove", "path" => path}), do: at(value, path, &remove/2)

  defp step(value, %{"op" => "replace", "path" => path, "value" => new}) do
    if path == "", do: {:ok, new}, else: at(value, path, &replace(&1, &2, new))
  end

  defp step(value, %{"op" => "copy", "from" => from, "path" => path}),
    do: with({:ok, found} <- get(value, from), do: step(value, %{"op" => "add", "path" => path, "value" => found}))

  defp step(value, %{"op" => "move", "from" => from, "path" => path}) when is_binary(from) and is_binary(path) do
    if String.starts_with?(path, from <> "/") do
      {:error, "#{from} cannot be moved into itself"}
    else
      with {:ok, found} <- get(value, from),
           {:ok, value} <- step(value, %{"op" => "remove", "path" => from}),
           do: step(value, %{"op" => "add", "path" => path, "value" => found})
    end
  end

  defp step(value, %{"op" => "test", "path" => path, "value" => expected}) do
    with {:ok, found} <- get(value, path),
         do: if(found == expected, do: {:ok, value}, else: {:error, "#{path} is not that value"})
  end

  defp step(_, %{"op" => op}) when op in ~w(add replace test), do: {:error, "#{op} needs a path and a value"}
  defp step(_, %{"op" => "remove"}), do: {:error, "remove needs a path"}
  defp step(_, %{"op" => op}) when op in ~w(move copy), do: {:error, "#{op} needs a from and a path"}
  defp step(_, _), do: {:error, "op is add, remove, replace, move, copy or test"}

  @doc "The value at a pointer."
  @spec get(term, String.t()) :: {:ok, term} | {:error, String.t()}
  def get(value, path) do
    with {:ok, keys} <- keys(path) do
      Enum.reduce_while(keys, {:ok, value}, fn key, {:ok, value} ->
        case inside(value, key) do
          {:ok, value} -> {:cont, {:ok, value}}
          :error -> {:halt, {:error, "there is nothing at #{path}"}}
        end
      end)
    end
  end

  @doc "A pointer from its parts, which may hold any character."
  def pointer(parts), do: Enum.map_join(parts, &("/" <> escape(to_string(&1))))

  @doc "The parts of a pointer."
  def keys(""), do: {:ok, []}
  def keys("/" <> rest), do: {:ok, rest |> String.split("/") |> Enum.map(&unescape/1)}
  def keys(_), do: {:error, "a path is empty or begins with /"}

  defp escape(part), do: part |> String.replace("~", "~0") |> String.replace("/", "~1")
  defp unescape(part), do: part |> String.replace("~1", "/") |> String.replace("~0", "~")

  # the last part of the path is for `fun`, which is given what holds it
  defp at(_, "", _), do: {:error, "the whole can only be replaced"}

  defp at(value, path, fun) do
    with {:ok, keys} <- keys(path) do
      case down(value, keys, fun) do
        :error -> {:error, "there is nothing at #{path}"}
        done -> done
      end
    end
  end

  defp down(value, [key], fun), do: fun.(value, key)

  defp down(value, [key | rest], fun) do
    with {:ok, inner} <- inside(value, key), {:ok, inner} <- down(inner, rest, fun), do: replace(value, key, inner)
  end

  defp inside(%{} = map, key), do: Map.fetch(map, key)
  defp inside(list, key) when is_list(list), do: with({:ok, i} <- index(list, key, 0), do: {:ok, Enum.at(list, i)})
  defp inside(_, _), do: :error

  defp add(%{} = map, key, new), do: {:ok, Map.put(map, key, new)}
  defp add(list, "-", new) when is_list(list), do: {:ok, list ++ [new]}

  defp add(list, key, new) when is_list(list),
    do: with({:ok, i} <- index(list, key, 1), do: {:ok, List.insert_at(list, i, new)})

  defp add(_, _, _), do: :error

  defp replace(%{} = map, key, new) when is_map_key(map, key), do: {:ok, Map.put(map, key, new)}

  defp replace(list, key, new) when is_list(list),
    do: with({:ok, i} <- index(list, key, 0), do: {:ok, List.replace_at(list, i, new)})

  defp replace(_, _, _), do: :error

  defp remove(%{} = map, key) when is_map_key(map, key), do: {:ok, Map.delete(map, key)}

  defp remove(list, key) when is_list(list),
    do: with({:ok, i} <- index(list, key, 0), do: {:ok, List.delete_at(list, i)})

  defp remove(_, _), do: :error

  # `more` is 1 where the place after the last one counts too
  defp index(list, key, more) do
    with true <- key =~ ~r/\A(0|[1-9][0-9]{0,8})\z/,
         i = String.to_integer(key),
         true <- i < length(list) + more,
         do: {:ok, i},
         else: (_ -> :error)
  end
end
