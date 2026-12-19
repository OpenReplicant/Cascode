defmodule Cascode.JSON do
  @moduledoc """
  A small JSON encoder and decoder for the ledger's lines (RFC 8259).

  Elixir 1.14, the floor, has no JSON module and the build takes no dependencies yet. Keys come back as strings;
  atoms other than `true`, `false` and `nil` encode as strings. Swap for Elixir's `JSON` once the floor is 1.18.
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

  @spec decode(String.t()) :: {:ok, term} | {:error, term}
  def decode(s) when is_binary(s) do
    {value, rest} = value(ws(s))

    case ws(rest) do
      "" -> {:ok, value}
      _ -> {:error, {:trailing, rest}}
    end
  catch
    {:json, reason} -> {:error, reason}
  end

  @spec decode!(String.t()) :: term
  def decode!(s) do
    case decode(s) do
      {:ok, v} -> v
      {:error, reason} -> raise ArgumentError, "invalid JSON: #{inspect(reason)}"
    end
  end

  defp ws(<<c, rest::binary>>) when c in [?\s, ?\t, ?\r, ?\n], do: ws(rest)
  defp ws(s), do: s

  defp value("null" <> r), do: {nil, r}
  defp value("true" <> r), do: {true, r}
  defp value("false" <> r), do: {false, r}
  defp value("\"" <> r), do: string(r, [])
  defp value("[" <> r), do: array(ws(r), [])
  defp value("{" <> r), do: object(ws(r), %{})
  defp value(<<c, _::binary>> = s) when c == ?- or c in ?0..?9, do: number(s)
  defp value(s), do: throw({:json, {:unexpected, String.slice(s, 0, 20)}})

  defp array("]" <> r, []), do: {[], r}

  defp array(s, acc) do
    {v, r} = value(ws(s))

    case ws(r) do
      "," <> r -> array(r, [v | acc])
      "]" <> r -> {Enum.reverse([v | acc]), r}
      r -> throw({:json, {:expected_comma_or_bracket, String.slice(r, 0, 20)}})
    end
  end

  defp object("}" <> r, acc) when acc == %{}, do: {acc, r}

  defp object("\"" <> s, acc) do
    {k, r} = string(s, [])

    case ws(r) do
      ":" <> r ->
        {v, r} = value(ws(r))
        acc = Map.put(acc, k, v)

        case ws(r) do
          "," <> r -> object(ws(r), acc)
          "}" <> r -> {acc, r}
          r -> throw({:json, {:expected_comma_or_brace, String.slice(r, 0, 20)}})
        end

      r ->
        throw({:json, {:expected_colon, String.slice(r, 0, 20)}})
    end
  end

  defp object(s, _), do: throw({:json, {:expected_key, String.slice(s, 0, 20)}})

  defp string("\"" <> r, acc), do: {acc |> Enum.reverse() |> IO.iodata_to_binary(), r}
  defp string("\\\"" <> r, acc), do: string(r, [?" | acc])
  defp string("\\\\" <> r, acc), do: string(r, [?\\ | acc])
  defp string("\\/" <> r, acc), do: string(r, [?/ | acc])
  defp string("\\b" <> r, acc), do: string(r, [?\b | acc])
  defp string("\\f" <> r, acc), do: string(r, [?\f | acc])
  defp string("\\n" <> r, acc), do: string(r, [?\n | acc])
  defp string("\\r" <> r, acc), do: string(r, [?\r | acc])
  defp string("\\t" <> r, acc), do: string(r, [?\t | acc])

  defp string(<<"\\u", hi::binary-size(4), "\\u", lo::binary-size(4), r::binary>> = s, acc) do
    h = hex(hi)
    l = hex(lo)

    if h in 0xD800..0xDBFF and l in 0xDC00..0xDFFF do
      string(r, [<<0x10000 + (h - 0xD800) * 0x400 + (l - 0xDC00)::utf8>> | acc])
    else
      <<_::binary-size(6), r::binary>> = s
      string(r, [<<h::utf8>> | acc])
    end
  end

  defp string(<<"\\u", h::binary-size(4), r::binary>>, acc), do: string(r, [<<hex(h)::utf8>> | acc])
  defp string(<<c::utf8, r::binary>>, acc) when c >= 0x20 and c != ?\\, do: string(r, [<<c::utf8>> | acc])
  defp string(s, _), do: throw({:json, {:bad_string, String.slice(s, 0, 20)}})

  defp hex(h) do
    case Integer.parse(h, 16) do
      {n, ""} -> n
      _ -> throw({:json, {:bad_escape, h}})
    end
  end

  defp number(s) do
    [num | _] = Regex.run(~r/^-?(0|[1-9]\d*)(\.\d+)?([eE][+-]?\d+)?/, s) || throw({:json, {:bad_number, s}})
    rest = binary_part(s, byte_size(num), byte_size(s) - byte_size(num))

    if String.contains?(num, [".", "e", "E"]) do
      {float!(num), rest}
    else
      {String.to_integer(num), rest}
    end
  end

  # "1e5" has no fraction, which Float.parse accepts but :erlang.binary_to_float does not
  defp float!(num) do
    {f, ""} = Float.parse(num)
    f
  end
end
