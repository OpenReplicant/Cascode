defmodule Cascode.Talk do
  @moduledoc """
  A conversation as text for a `Cascode.Slot`, always put together the same way, so that the model server has all of it but the newest words in its cache: who the
  model is (`front`), what is `known` from before, and the exchanges.

      talk = Cascode.Talk.new(how, "You are a friend of the person you talk to. Short sentences.")
      {:ok, reply, tokens} = Cascode.Slot.stream(slot, Cascode.Talk.prompt(talk, "Morning!"), [], "", &(&2 <> &1))
      talk = Cascode.Talk.add(talk, "Morning!", reply, tokens)

  `how` is the model's template, as in `Cascode.Slot`; `Cascode.Slot.how/1` asks the server for it. Whatever comes before the newest exchange must not change: one other word at the
  start, and everything is read again. So what is learned during a talk is not put into `known` until the talk is made shorter (`short/3`), which is read anew anyway.
  """
  alias Cascode.Slot

  @enforce_keys [:how]
  defstruct [:how, front: "", known: [], turns: [], size: 0]

  @type t :: %__MODULE__{
          how: map,
          front: String.t(),
          known: [String.t()],
          turns: [{String.t(), String.t()}],
          size: non_neg_integer
        }

  @doc "A new one. `known`: lines that hold from before."
  @spec new(map, String.t(), [String.t()]) :: t
  def new(how, front, known \\ []), do: %__MODULE__{how: how, front: front, known: known}

  @doc "All of it, up to where the next message begins."
  @spec before(t) :: String.t()
  def before(%__MODULE__{} = talk) do
    %{"system" => [a, b], "user" => [c, d], "reply" => [e, f]} = talk.how
    known = if talk.known == [], do: "", else: "\n\nWhat you know from before:\n" <> Enum.join(talk.known, "\n")
    a <> talk.front <> known <> b <> Enum.map_join(talk.turns, "", fn {q, r} -> c <> q <> d <> e <> r <> f end)
  end

  @doc "The same and the beginning of a message, to be read ahead (`Cascode.Slot.read/2`)."
  def ahead(talk, text \\ ""), do: before(talk) <> hd(talk.how["user"]) <> Slot.plain(text)

  @doc "The prompt for a message; `start` is how the reply begins."
  def prompt(talk, text, start \\ "") do
    %{"user" => [_, d], "reply" => [e, _]} = talk.how
    ahead(talk, text) <> d <> e <> start
  end

  @doc "The exchange is part of it now. `size`: how many tokens it all has, as `Cascode.Slot.stream/5` gives it."
  @spec add(t, String.t(), String.t(), non_neg_integer) :: t
  def add(talk, asked, reply, size), do: %{talk | turns: talk.turns ++ [{Slot.plain(asked), reply}], size: size}

  @doc "Only its last `stay` exchanges, with what is known by now. The size is reckoned from the length until the model has read it."
  @spec short(t, pos_integer, [String.t()]) :: t
  def short(talk, stay, known) do
    new = %{talk | turns: Enum.take(talk.turns, -stay), known: known}
    %{new | size: div(talk.size * byte_size(before(new)), max(byte_size(before(talk)), 1))}
  end
end
