defmodule Cascode.Card do
  @moduledoc """
  Reads one JSON object while a model is still writing it, so that each value is acted on as it comes.

      {events, card} = Cascode.Card.feed(Cascode.Card.new(), ~s({"say": "Hel))
      #=> {[{"say", "Hel", false}], card}

  An event is `{key, value, whole}`. The text of a string comes in pieces, `whole` false, and ends with `{key, "", true}`.
  A list gives each item when that is whole; numbers, `true`, `false` and `null` come whole. An object inside is not read.
  What the program itself wrote as the beginning of the object is fed first, and its events are dropped.
  """
  defstruct key: nil, in: :between, list: false, text: "", bare: ""

  @type t :: %__MODULE__{}
  @type event :: {String.t(), term, boolean}

  def new, do: %__MODULE__{}

  @spec feed(t, String.t()) :: {[event], t}
  def feed(%__MODULE__{} = card, piece) do
    {events, card} = piece |> String.codepoints() |> Enum.reduce({[], card}, &step/2)
    {events |> Enum.reverse() |> join(), card}
  end

  # inside a string
  defp step(c, {out, %{in: :escape} = s}), do: piece(unescape(c), out, %{s | in: :string})
  defp step("\\", {out, %{in: :string} = s}), do: {out, %{s | in: :escape}}
  defp step("\"", {out, %{in: :string, key: nil} = s}), do: {out, %{s | in: :between, key: s.text}}
  defp step("\"", {out, %{in: :string, list: true} = s}), do: {[{s.key, s.text, true} | out], %{s | in: :between}}
  defp step("\"", {out, %{in: :string} = s}), do: {[{s.key, "", true} | out], %{s | in: :between}}
  defp step(c, {out, %{in: :string} = s}), do: piece(c, out, s)
  # four hexadecimal digits
  defp step(c, {out, %{in: {:hex, got}} = s}) when byte_size(got) < 3, do: {out, %{s | in: {:hex, got <> c}}}

  defp step(c, {out, %{in: {:hex, got}} = s}) do
    char =
      case Integer.parse(got <> c, 16) do
        {n, ""} when n not in 0xD800..0xDFFF -> <<n::utf8>>
        _ -> "\uFFFD"
      end

    piece(char, out, %{s | in: :string})
  end

  # between them
  defp step("\"", {out, s}), do: {out, %{s | in: :string, text: ""}}
  defp step("[", {out, s}), do: {out, %{s | list: true}}

  defp step(c, {out, s}) when c in [",", "]", "}"] do
    out = if s.bare == "", do: out, else: [{s.key, Cascode.JSON.decode!(s.bare), true} | out]
    s = %{s | bare: "", list: s.list and c != "]"}
    {out, if(c == "," and not s.list, do: %{s | key: nil}, else: s)}
  end

  defp step(c, acc) when c in [":", " ", "\n", "\r", "\t", "{"], do: acc
  defp step(c, {out, s}), do: {out, %{s | bare: s.bare <> c}}

  defp piece(:hex, out, s), do: {out, %{s | in: {:hex, ""}}}
  defp piece(c, out, %{key: key, list: false} = s) when key != nil, do: {[{key, c, false} | out], s}
  defp piece(c, out, s), do: {out, %{s | text: s.text <> c}}

  defp unescape("n"), do: "\n"
  defp unescape("t"), do: "\t"
  defp unescape("r"), do: "\r"
  defp unescape("b"), do: "\b"
  defp unescape("f"), do: "\f"
  defp unescape("u"), do: :hex
  defp unescape(c), do: c

  defp join([{key, a, false}, {key, b, false} | rest]), do: join([{key, a <> b, false} | rest])
  defp join([event | rest]), do: [event | join(rest)]
  defp join([]), do: []
end
