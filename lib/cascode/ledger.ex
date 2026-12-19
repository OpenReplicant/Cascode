defmodule Cascode.Ledger do
  @moduledoc """
  The ledger: every decision and outcome, appended to a file, one JSON object per line, each line chained to the
  one before by a hash.

  A line is `{"seq": n, "at": iso8601, "prev": hash of line n-1, "hash": h, "entry": {...}}`, where `h` is the
  SHA-256 (hex) of the canonical JSON (sorted keys, no spaces) of the line without `"hash"`, and the first line's
  `prev` is 64 zeros. Changing, removing or reordering a line breaks the chain from there on, and `verify/1` finds
  it. Entry kinds: `decision`, `taught` and `outcome` (see `Cascode`).

  An append returns only after its line is written and synced, so a crash of the process holding the ledger loses
  nothing that was acknowledged: opened again, the ledger verifies its file and carries on from the last line. A
  torn last line (a crash in the middle of a write) was never acknowledged and is cut off. A broken chain anywhere
  else refuses to open, since appending to it would hide the break.
  """

  @genesis String.duplicate("0", 64)

  @enforce_keys [:path, :io, :seq, :prev]
  defstruct [:path, :io, :seq, :prev]

  @type t :: %__MODULE__{}

  @doc """
  Opens a ledger file for appending, creating it if needed: cuts a torn last line, verifies the chain and carries
  on from the last line. One writer per file; the file closes when the process that opened it exits.
  """
  @spec open(Path.t()) :: {:ok, t} | {:error, term}
  def open(path) do
    File.mkdir_p!(Path.dirname(path))
    cut_torn_line(path)
    lines = read_lines(path)

    with {:ok, _} <- check_chain(lines),
         {:ok, io} <- :file.open(path, [:append, :binary, :raw]) do
      last = List.last(lines)
      {:ok, %__MODULE__{path: path, io: io, seq: (last && last["seq"]) || 0, prev: (last && last["hash"]) || @genesis}}
    end
  end

  @doc "Appends an entry (a JSON-shaped map); returns its sequence number once the line is written and synced."
  @spec append(t, map) :: {:ok, pos_integer, t}
  def append(%__MODULE__{io: io, seq: seq, prev: prev} = ledger, entry) when is_map(entry) do
    line = %{"seq" => seq + 1, "at" => DateTime.utc_now() |> DateTime.to_iso8601(), "prev" => prev, "entry" => entry}
    line = Map.put(line, "hash", hash(line))
    :ok = :file.write(io, [Cascode.JSON.encode!(line), ?\n])
    :ok = :file.datasync(io)
    {:ok, seq + 1, %{ledger | seq: seq + 1, prev: line["hash"]}}
  end

  @doc "Closes the file."
  def close(%__MODULE__{io: io}), do: :file.close(io)

  @doc "Every line of a ledger file, oldest first (keys as strings)."
  @spec read(Path.t()) :: [map]
  def read(path), do: read_lines(path)

  @doc "Checks a ledger file's chain: `{:ok, number_of_lines}` or `{:error, {:broken_at, seq}}`."
  @spec verify(Path.t()) :: {:ok, non_neg_integer} | {:error, {:broken_at, term}}
  def verify(path), do: path |> read_lines() |> check_chain()

  @doc "A line's hash: SHA-256 (hex) of its canonical JSON without the `\"hash\"` key."
  def hash(line),
    do: :crypto.hash(:sha256, Cascode.JSON.encode!(Map.delete(line, "hash"))) |> Base.encode16(case: :lower)

  defp check_chain(lines) do
    lines
    |> Enum.reduce_while({@genesis, 0}, fn line, {prev, n} ->
      if line["prev"] == prev and line["seq"] == n + 1 and line["hash"] == hash(line),
        do: {:cont, {line["hash"], n + 1}},
        else: {:halt, {:broken, n + 1}}
    end)
    |> case do
      {:broken, at} -> {:error, {:broken_at, at}}
      {_, n} -> {:ok, n}
    end
  end

  defp cut_torn_line(path) do
    with {:ok, data} <- File.read(path), true <- data != "" and not String.ends_with?(data, "\n") do
      keep =
        case :binary.matches(data, "\n") do
          [] -> 0
          ms -> ms |> List.last() |> elem(0) |> Kernel.+(1)
        end

      {:ok, f} = :file.open(path, [:read, :write, :binary, :raw])
      {:ok, _} = :file.position(f, keep)
      :ok = :file.truncate(f)
      :ok = :file.close(f)
    end
  end

  # every complete line; a line that does not parse is kept as unreadable, which breaks the chain. The part after
  # the last newline is a line still being written (or torn) and not yet part of the ledger.
  defp read_lines(path) do
    case File.read(path) do
      {:ok, data} ->
        for l <- data |> String.split("\n") |> Enum.drop(-1) do
          case Cascode.JSON.decode(l) do
            {:ok, m} when is_map(m) -> m
            _ -> %{"unreadable" => l}
          end
        end

      {:error, :enoent} ->
        []
    end
  end
end
