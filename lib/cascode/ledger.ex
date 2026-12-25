defmodule Cascode.Ledger do
  @moduledoc """
  The ledger: every decision and outcome, appended to a file, one JSON object per line, each line chained to the
  one before by a hash.

  A line is `{"seq": n, "at": iso8601, "prev": hash of line n-1, "hash": h, "entry": {...}}`, where `h` is the
  SHA-256 (hex) of the canonical JSON (sorted keys, no spaces) of the line without `"hash"`, and the first line's
  `prev` is 64 zeros. Changing, removing or reordering a line breaks the chain from there on, and `verify/1` finds
  it. Entry kinds are listed in `Cascode`.

  An append returns only after its line is written and synced, so a crash of the process holding the ledger loses
  nothing that was acknowledged: opened again, the ledger verifies its file and carries on from the last line. A
  torn last line (a crash in the middle of a write) was never acknowledged and is cut off. A broken chain anywhere
  else refuses to open, since appending to it would hide the break.

  `open(:memory)` is a ledger without a file: the same, but its lines are in its process only and are gone with it.
  Its `path` is then `{:memory, pid}`, which `read/1` and `verify/1` take as well.

  An open ledger is a process, the file's one writer, so any process may append to it, look up an entry (`fetch/2`) or
  follow what is written (`follow/1`), also while a decision is being made. It ends with the process that opened it.
  """
  use GenServer

  @genesis String.duplicate("0", 64)
  # a ledger whose owner was just killed may still be closing
  @closing 5_000

  @enforce_keys [:path, :pid]
  defstruct [:path, :pid]

  @type t :: %__MODULE__{path: Path.t() | {:memory, pid}, pid: pid}

  @doc """
  Opens a ledger file for appending, creating it if needed: cuts a torn last line, verifies the chain and carries
  on from the last line. A file that is open already is `{:error, :already_open}`.
  """
  @spec open(Path.t() | :memory) :: {:ok, t} | {:error, term}
  def open(:memory) do
    with {:ok, pid} <- GenServer.start_link(__MODULE__, :memory), do: {:ok, %__MODULE__{path: {:memory, pid}, pid: pid}}
  end

  def open(path) do
    with {:ok, pid} <- GenServer.start_link(__MODULE__, path), do: {:ok, %__MODULE__{path: path, pid: pid}}
  end

  @doc "Appends an entry (a JSON-shaped map); returns its sequence number once the line is written and synced."
  @spec append(t, map) :: {:ok, pos_integer, t}
  def append(%__MODULE__{pid: pid} = ledger, entry) when is_map(entry),
    do: {:ok, GenServer.call(pid, {:append, entry}, :infinity), ledger}

  @doc "Entry `seq`, or `nil`."
  @spec fetch(t, integer) :: map | nil
  def fetch(%__MODULE__{pid: pid}, seq), do: GenServer.call(pid, {:fetch, seq}, :infinity)

  @doc "When entry `seq` was written, or `nil`."
  @spec at(t, integer | nil) :: DateTime.t() | nil
  def at(%__MODULE__{pid: pid}, seq) do
    with %{"at" => at} <- GenServer.call(pid, {:line, seq}, :infinity) do
      {:ok, at, _} = DateTime.from_iso8601(at)
      at
    end
  end

  @doc "The number of the last entry, 0 when there is none."
  @spec last(t) :: non_neg_integer
  def last(%__MODULE__{pid: pid}), do: GenServer.call(pid, :last, :infinity)

  @doc "The `run_end` entry of run `run`, or `nil`."
  @spec run_end(t, integer) :: map | nil
  def run_end(%__MODULE__{pid: pid}, run), do: GenServer.call(pid, {:run_end, run}, :infinity)

  @doc "Whether what an operator says is stopped (`Cascode.Operator.Check`): `{operator, by, said}`."
  @spec stopped?(t, {String.t(), String.t() | nil, String.t()}) :: boolean
  def stopped?(%__MODULE__{pid: pid}, said), do: GenServer.call(pid, {:stopped?, said}, :infinity)

  @doc """
  Sends the calling process every line from now on, as `{Cascode.Ledger, line}`, until it ends. What it appends itself has
  arrived by the time `append/2` returns.
  """
  @spec follow(t) :: :ok
  def follow(%__MODULE__{pid: pid}), do: GenServer.call(pid, :follow, :infinity)

  @doc "Closes the file."
  def close(%__MODULE__{pid: pid}), do: GenServer.stop(pid)

  ## The process

  @impl true
  def init(:memory) do
    Process.flag(:trap_exit, true)
    {:ok, new(%{})}
  end

  def init(path) do
    # so that it ends with its owner, however that ends
    Process.flag(:trap_exit, true)
    File.mkdir_p!(Path.dirname(path))

    with :ok <- claim({__MODULE__, node(), Path.expand(path)}) do
      cut_torn_line(path)
      lines = read_lines(path)

      with {:ok, seq} <- check_chain(lines), {:ok, io} <- :file.open(path, [:read, :append, :binary, :raw]) do
        s = new(%{io: io, seq: seq})
        {:ok, path |> sizes() |> Enum.zip(lines) |> Enum.reduce(s, fn {size, line}, s -> keep(s, line, size) end)}
      end
    end
  end

  defp new(more) do
    empty = %{io: nil, seq: 0, prev: @genesis, at: 0, lines: %{}, ends: %{}, stopped: MapSet.new(), followers: %{}}
    Map.merge(empty, more)
  end

  defp claim(name) do
    with :no <- :global.register_name(name, self()), pid when is_pid(pid) <- :global.whereis_name(name) do
      ref = Process.monitor(pid)

      receive do
        {:DOWN, ^ref, _, _, _} -> claim(name)
      after
        @closing -> {:error, :already_open}
      end
    else
      :yes -> :ok
      :undefined -> claim(name)
    end
  end

  @impl true
  def handle_call({:append, entry}, _from, s) do
    line = %{
      "seq" => s.seq + 1,
      "at" => DateTime.utc_now() |> DateTime.to_iso8601(),
      "prev" => s.prev,
      "entry" => entry
    }

    line = Map.put(line, "hash", hash(line))
    data = Cascode.JSON.encode!(line) <> "\n"
    if s.io, do: :ok = write(s.io, data)
    for {_, pid} <- s.followers, do: send(pid, {__MODULE__, line})
    {:reply, s.seq + 1, keep(%{s | seq: s.seq + 1}, line, if(s.io, do: byte_size(data), else: data))}
  end

  def handle_call(:lines, _from, s),
    do: {:reply, for(seq <- 1..s.seq//1, do: line(s, seq)), s}

  def handle_call({:fetch, seq}, _from, s), do: {:reply, entry(s, seq), s}
  def handle_call(:last, _from, s), do: {:reply, s.seq, s}
  def handle_call({:line, seq}, _from, s), do: {:reply, line(s, seq), s}
  def handle_call({:run_end, run}, _from, s), do: {:reply, entry(s, s.ends[run]), s}

  def handle_call({:stopped?, said}, _from, s), do: {:reply, said in s.stopped, s}

  def handle_call(:follow, {pid, _}, s),
    do: {:reply, :ok, put_in(s.followers[Process.monitor(pid)], pid)}

  @impl true
  def handle_info({:DOWN, ref, _, _, _}, s), do: {:noreply, %{s | followers: Map.delete(s.followers, ref)}}
  def handle_info(_, s), do: {:noreply, s}

  # entries can hold what a person wrote
  @impl true
  def format_status(status),
    do: Map.new(status, fn {k, v} -> {k, if(k in [:state, :message, :log], do: :left_out, else: v)} end)

  defp write(io, data), do: with(:ok <- :file.write(io, data), do: :file.datasync(io))

  # where each line is in the file, so that none is kept in memory; without a file, the line
  defp keep(s, line, data) when is_binary(data),
    do: note(%{s | lines: Map.put(s.lines, line["seq"], data), prev: line["hash"]}, line)

  defp keep(s, line, size),
    do: note(%{s | lines: Map.put(s.lines, line["seq"], {s.at, size}), at: s.at + size, prev: line["hash"]}, line)

  defp note(s, line) do
    case line["entry"] do
      %{"kind" => "run_end", "run" => run} ->
        put_in(s.ends[run], line["seq"])

      %{"kind" => "stopped", "operator" => o, "by" => by, "said" => v} ->
        update_in(s.stopped, &MapSet.put(&1, {o, by, v}))

      %{"kind" => "resumed", "operator" => o, "by" => by, "said" => v} ->
        update_in(s.stopped, &MapSet.delete(&1, {o, by, v}))

      _ ->
        s
    end
  end

  defp entry(s, seq), do: with(%{} = line <- line(s, seq), do: line["entry"])

  defp line(s, seq) do
    case s.lines[seq] do
      nil ->
        nil

      {at, size} ->
        {:ok, data} = :file.pread(s.io, at, size)
        Cascode.JSON.decode!(data)

      data ->
        Cascode.JSON.decode!(data)
    end
  end

  defp sizes(path) do
    case File.read(path) do
      {:ok, data} -> for l <- data |> String.split("\n") |> Enum.drop(-1), do: byte_size(l) + 1
      {:error, :enoent} -> []
    end
  end

  @doc "Every line of a ledger file, oldest first (keys as strings)."
  @spec read(Path.t() | :memory | {:memory, pid}) :: [map]
  def read(:memory), do: []
  def read({:memory, pid}), do: GenServer.call(pid, :lines, :infinity)
  def read(path), do: read_lines(path)

  @doc "Checks a ledger file's chain: `{:ok, number_of_lines}` or `{:error, {:broken_at, seq}}`."
  @spec verify(Path.t() | {:memory, pid}) :: {:ok, non_neg_integer} | {:error, {:broken_at, term}}
  def verify(path), do: path |> read() |> check_chain()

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
