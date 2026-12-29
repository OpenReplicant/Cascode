defmodule Cascode.Options do
  @moduledoc false
  # `Keyword`'s functions that raise, but naming only the option: theirs quote all that was given, and that may hold keys.

  def validate!(opts, allowed) do
    known = for a <- allowed, do: if(is_atom(a), do: a, else: elem(a, 0))
    given = Keyword.keys(opts)

    case {Enum.uniq(given) -- known, Enum.uniq(given -- Enum.uniq(given))} do
      {[], []} -> Keyword.validate!(opts, allowed)
      {[], twice} -> raise ArgumentError, "given twice: #{names(twice)}"
      {unknown, _} -> raise ArgumentError, "unknown options: #{names(unknown)}; there are #{names(known)}"
    end
  end

  def fetch!(opts, name) do
    case Keyword.fetch(opts, name) do
      {:ok, value} -> value
      :error -> raise ArgumentError, "the option #{inspect(name)} is needed"
    end
  end

  defp names(names), do: Enum.map_join(names, ", ", &inspect/1)
end
