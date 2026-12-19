defmodule Cascode.JSON do
  @moduledoc """
  JSON with sorted keys and no spaces, which the ledger's hashes and the tiers' input keys are computed over.

  Elixir's `JSON` does not sort keys, so encoding is done here; decoding is Elixir's. Keys come back as strings;
  atoms other than `true`, `false` and `nil` encode as strings.
  """

  @spec encode!(term) :: String.t()
  def encode!(term), do: term |> enc() |> IO.iodata_to_binary()

  defp enc(nil), do: "null"
  defp enc(true), do: "true"
  defp enc(false), do: "false"
  defp enc(a) when is_atom(a), do: enc(Atom.to_string(a))
  defp enc(i) when is_integer(i), do: Integer.to_string(i)
  defp enc(f) when is_float(f), do: :erlang.float_to_binary(f, [:short])
  defp enc(s) when is_binary(s), do: [?", escape(s), ?"]
  defp enc(l) when is_list(l), do: [?[, Enum.map_intersperse(l, ?,, &enc/1), ?]]

  defp enc(m) when is_map(m) and not is_struct(m) do
    pairs = m |> Enum.map(fn {k, v} -> {key(k), v} end) |> Enum.sort()
    [?{, Enum.map_intersperse(pairs, ?,, fn {k, v} -> [enc(k), ?:, enc(v)] end), ?}]
  end

  defp enc(other), do: raise(ArgumentError, "cannot encode as JSON: #{inspect(other)}")

  defp key(k) when is_binary(k), do: k
  defp key(k) when is_atom(k) and k not in [nil, true, false], do: Atom.to_string(k)
  defp key(k), do: raise(ArgumentError, "a JSON key must be a string or an atom: #{inspect(k)}")

  defp escape(s) do
    for <<c::utf8 <- s>>, into: "" do
      case c do
        ?" -> "\\\""
        ?\\ -> "\\\\"
        ?\n -> "\\n"
        ?\r -> "\\r"
        ?\t -> "\\t"
        c when c < 0x20 -> "\\u" <> String.pad_leading(Integer.to_string(c, 16), 4, "0")
        c -> <<c::utf8>>
      end
    end
  end

  defdelegate decode(s), to: JSON
  defdelegate decode!(s), to: JSON
end
