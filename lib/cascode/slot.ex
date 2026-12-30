defmodule Cascode.Slot do
  @moduledoc """
  One line of work on a llama.cpp server (`--parallel N --kv-unified`): the same model, with a cache of its own for what it
  has read. One slot may hold a talk while another does small jobs that the talk should not be filled with.

  It speaks the server's own `POST /completion`, since a grammar for each part of an answer, and going on from text that the
  program wrote, are not in OpenAI's API.

    * `:url`, and `:id`, the slot's number;
    * `:how`, the model's template: `"system"`, `"user"` and `"reply"`, each `[before, after]`, and `"sampling"` (`how/1` asks the server);
    * `:gate`, for work that gives way: `gate/0` makes one, `open/1` and `shut/1` turn it. While it is shut `read/2` and
      `write/4` wait; what they have read stays in the slot, so that costs nothing.

  The connection belongs to the calling process. Stopping that process stops the model.
  """
  alias Cascode.{HTTP, JSON}

  @enforce_keys [:url, :how]
  defstruct [:url, :how, :gate, id: 0, piece: 1800, wait: 180_000]

  @type t :: %__MODULE__{}

  @doc "A gate, open."
  def gate, do: tap(:atomics.new(1, []), &open/1)
  def open(gate), do: :atomics.put(gate, 1, 1)
  def shut(gate), do: :atomics.put(gate, 1, 0)
  defp open?(%{gate: nil}), do: true
  defp open?(%{gate: gate}), do: :atomics.get(gate, 1) == 1

  @doc """
  The template of the model that a llama.cpp server at `url` runs, for `:how`: `{:ok, how}`. The server is asked how it writes a conversation (`POST /apply-template`), with
  thinking off.
  Where an answer of the assistant's begins otherwise in the history than when it is asked for, as with models that think, it is always the latter, so that
  the history is what the slot has read.
  """
  @spec how(String.t()) :: {:ok, map} | {:error, term}
  def how(url) do
    said = fn role, text -> %{"role" => role, "content" => text} end

    messages = [
      said.("system", "@@S"),
      said.("user", "@@U"),
      said.("assistant", "@@R"),
      said.("user", "@@V")
    ]

    # a talk has no time for a model that thinks aloud before it speaks; a template that knows nothing of it takes no notice
    quick = %{"enable_thinking" => false}
    body = JSON.encode!(%{"messages" => messages, "add_generation_prompt" => true, "chat_template_kwargs" => quick})

    with {:ok, 200, got} <- HTTP.fetch("POST", url <> "/apply-template", json(), body, 10_000),
         {:ok, %{"prompt" => prompt}} <- JSON.decode(got),
         [a, b, _, c, d] <- String.split(prompt, ["@@S", "@@U", "@@R", "@@V"]) do
      # what stands before each message of the user's ends alike; what is left ends the message before it
      user = common_end(b, c)
      cut = &binary_part(&1, 0, byte_size(&1) - byte_size(user))
      {:ok, %{"system" => [a, cut.(b)], "user" => [user, ""], "reply" => [d, cut.(c)]}}
    else
      {:ok, status, _} when status != 200 -> {:error, {:status, status}}
      {:error, why} -> {:error, why}
      _ -> {:error, "its template cannot be taken apart"}
    end
  end

  defp common_end(a, b) do
    [a, b]
    |> Enum.map(&(&1 |> String.codepoints() |> Enum.reverse()))
    |> Enum.zip_with(fn [x, y] -> x == y && x end)
    |> Enum.take_while(& &1)
    |> Enum.reverse()
    |> Enum.join()
  end

  @doc "Reads a prompt and writes nothing, so that only what comes after it is left to read. In pieces, if there is a gate."
  @spec read(t, String.t()) :: :ok | {:error, term}
  def read(slot, prompt) do
    ends = if slot.gate, do: Enum.take_every(0..String.length(prompt)//1, slot.piece) |> Enum.drop(1), else: []

    Enum.reduce_while(ends ++ [nil], :ok, fn at, :ok ->
      pass(slot)
      part = if at, do: String.slice(prompt, 0, at), else: prompt

      case HTTP.fetch("POST", slot.url <> "/completion", json(), body(slot, part, n_predict: 0), slot.wait) do
        {:ok, 200, _} -> {:cont, :ok}
        other -> {:halt, failed(other)}
      end
    end)
  end

  @doc """
  Lets the model go on from `prompt`: `fun.(piece, acc)` for each piece it writes. `opts` go to the server (`n_predict`,
  `grammar`, `stop`). Gives `{:ok, acc, tokens}`, the number of tokens the slot now holds.
  """
  @spec stream(t, String.t(), keyword, acc, (String.t(), acc -> acc)) :: {:ok, acc, non_neg_integer} | {:error, term}
        when acc: term
  def stream(slot, prompt, opts, acc, fun) do
    start = %{acc: acc, rest: "", status: nil, tokens: nil}

    got = fn
      {:head, status, _}, s ->
        %{s | status: status}

      {:data, data}, %{status: 200} = s ->
        {lines, [rest]} = (s.rest <> data) |> String.split("\n") |> Enum.split(-1)
        Enum.reduce(lines, %{s | rest: rest}, &line(&1, &2, fun))

      {:data, _}, s ->
        s
    end

    body = body(slot, prompt, [stream: true] ++ opts)

    case HTTP.request("POST", slot.url <> "/completion", json(), body, start, got, slot.wait) do
      {:ok, %{status: 200, tokens: n, acc: acc}} when n != nil -> {:ok, acc, n}
      {:ok, %{status: 200}} -> {:error, :cut_off}
      {:ok, %{status: status}} -> {:error, {:status, status}}
      {:error, why} -> {:error, why}
    end
  end

  defp line("data: {" <> json, s, fun) do
    said = JSON.decode!("{" <> json)
    s = if said["content"] in [nil, ""], do: s, else: %{s | acc: fun.(said["content"], s.acc)}
    if said["stop"], do: %{s | tokens: (said["tokens_evaluated"] || 0) + (said["tokens_predicted"] || 0)}, else: s
  end

  defp line(_, s, _), do: s

  @doc """
  A job: reads `text` under instructions of its own and writes at most `most` tokens. When the gate shuts it stops, and goes
  on later from its last word.
  """
  @spec write(t, String.t(), String.t(), pos_integer) :: {:ok, String.t()} | {:error, term}
  def write(slot, instructions, text, most) do
    %{"system" => [a, b], "user" => [c, d], "reply" => [e, _]} = slot.how
    head = a <> instructions <> b <> c <> text
    with :ok <- read(slot, head), do: write_on(slot, head <> d <> e, "", most)
  end

  defp write_on(_, _, out, left) when left <= 0, do: {:ok, String.trim(out)}

  defp write_on(slot, prompt, out, left) do
    pass(slot)

    try do
      stream(slot, prompt <> out, [n_predict: left, temperature: 0.2], {out, left}, fn piece, {out, left} ->
        now = {out <> piece, left - 1}
        if open?(slot), do: now, else: throw({:give_way, now})
      end)
    catch
      {:give_way, {out, left}} -> write_on(slot, prompt, out, left)
    else
      {:ok, {out, _}, _} -> {:ok, String.trim(out)}
      error -> error
    end
  end

  @doc "Text from outside, without anything that looks like the marks a model's turns are made of."
  def plain(text), do: String.replace(text, ~r/<\|?\/?[\w|]{1,20}\|?>/, " ")

  defp pass(slot) do
    unless open?(slot) do
      Process.sleep(100)
      pass(slot)
    end
  end

  defp body(slot, prompt, opts) do
    %{"id_slot" => slot.id, "prompt" => prompt, "cache_prompt" => true}
    |> Map.merge(slot.how["sampling"] || %{})
    |> Map.merge(Map.new(opts, fn {k, v} -> {to_string(k), v} end))
    |> JSON.encode!()
  end

  defp json, do: [{"content-type", "application/json"}]
  defp failed({:ok, status, _}), do: {:error, {:status, status}}
  defp failed(error), do: error
end
