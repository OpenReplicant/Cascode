defmodule Cascode.Ledger do
  @moduledoc """
  The ledger: every decision and match, appended to a file, one JSON object per line.

  An append returns only after its line is written and synced, so a crash of this process (or of any other child)
  loses nothing that was acknowledged: on restart the ledger reads its file back and carries on from the last
  sequence number. Lines are `{"seq": n, "at": iso8601, "entry": {...}}`.

  Build step 3 makes it hash-chained and settles the format against the ledger Python Cascode wrote; this step
  only needs it durable.
  """
  use GenServer

  def start_link(opts \\ []), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @doc "Appends an entry (a JSON-shaped map) and returns its sequence number once it is on disk."
  @spec append(map) :: {:ok, pos_integer}
  def append(entry) when is_map(entry), do: GenServer.call(__MODULE__, {:append, entry})

  @doc "The number of entries written."
  @spec count() :: non_neg_integer
  def count, do: GenServer.call(__MODULE__, :count)

  @doc "Every line, oldest first, read from the file (keys as strings)."
  @spec entries() :: [map]
  def entries, do: GenServer.call(__MODULE__, :entries)

  @doc "The file the ledger writes."
  def path, do: Application.fetch_env!(:cascode, :ledger_path)

  @impl true
  def init(_opts) do
    path = path()
    File.mkdir_p!(Path.dirname(path))
    last = path |> read_lines() |> List.last()
    seq = if last, do: last["seq"], else: 0
    {:ok, io} = :file.open(path, [:append, :binary, :raw])
    if torn?(path), do: :ok = :file.write(io, "\n")
    {:ok, %{path: path, io: io, seq: seq}}
  end

  @impl true
  def handle_call({:append, entry}, _from, %{io: io, seq: seq} = s) do
    seq = seq + 1
    at = DateTime.utc_now() |> DateTime.to_iso8601()
    line = Cascode.JSON.encode!(%{"seq" => seq, "at" => at, "entry" => entry})
    :ok = :file.write(io, [line, ?\n])
    :ok = :file.datasync(io)
    {:reply, {:ok, seq}, %{s | seq: seq}}
  end

  def handle_call(:count, _from, s), do: {:reply, s.seq, s}
  def handle_call(:entries, _from, s), do: {:reply, read_lines(s.path), s}

  @impl true
  def terminate(_reason, %{io: io}), do: :file.close(io)

  defp torn?(path) do
    case File.stat(path) do
      {:ok, %{size: size}} when size > 0 ->
        {:ok, f} = :file.open(path, [:read, :binary, :raw])
        {:ok, last} = :file.pread(f, size - 1, 1)
        :file.close(f)
        last != "\n"

      _ ->
        false
    end
  end

  # A torn last line (a crash in the middle of a write, before the reply) is skipped: it was never acknowledged.
  defp read_lines(path) do
    case File.read(path) do
      {:ok, data} ->
        data
        |> String.split("\n", trim: true)
        |> Enum.flat_map(fn l ->
          case Cascode.JSON.decode(l) do
            {:ok, m} -> [m]
            {:error, _} -> []
          end
        end)

      {:error, :enoent} ->
        []
    end
  end
end
