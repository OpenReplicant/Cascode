defmodule Cascode.Source.Files do
  @moduledoc """
  A source of events that follows a file or a folder, so that any program that can write a line or save a file is one too.
  It looks every so often, needs nothing of the system it runs on, and asks no model.

      children = [
        {Cascode.Session, name: :assistant, loop: [ledger_path: path, tiers: tiers]},
        {Cascode.Source.Files, session: :assistant, source: "inbox", path: "/srv/inbox", ledger: path}
      ]

  **A file** is followed by its lines, as `tail -F` does: each whole line that is added is an event `file.line`, whose `data`
  has the `line`, cut at `:text` characters (1000 when that is 0). It begins at the end of what is there. A file that is
  shorter than it was, or another one under the same name, is read from its start. With `:matches`, a regular expression,
  only the lines in which it finds something are told.

  **A folder** is followed by its files: `file.added`, `file.changed` and `file.removed`, whose `subject` is the file's name.
  `data` has its size in `bytes` and, with `:text`, the most characters of it, its `text` when it is one. What lies there at the
  first start is told of too. A file is told of once it was the same in two looks, so that one still being
  written is not read in half. It reads only the files right in the folder: no folder in it, no link, no name that begins with a dot,
  and the first 1000 by name.

  A picture or a recording in the folder is told of by its name and size, and stays where it is.

  **After a restart** it goes on where it was: its events say how far it came, and it reads them from the session's
  ledger (`:ledger`, the path). Without that it begins again. While the session does not take an event it is told again later,
  and nothing after it is read.

  Options, beside `:session`, `:path` and `:name`: `:source` (default the path), `:every` (2,000 ms), `:text` (0), `:matches`,
  `:ledger`, and `:untrusted` (`false`): say `true` when strangers write what is in the files (`Cascode.System2.Guard`).
  """
  use GenServer
  alias Cascode.{Ledger, Source}

  @chunk 65_536
  @most 1000

  def start_link(opts) do
    {name, opts} = Keyword.split(opts, [:name])
    GenServer.start_link(__MODULE__, opts, name)
  end

  @impl true
  def init(opts) do
    path = opts |> Cascode.Options.fetch!(:path) |> Path.expand()
    source = opts[:source] || path

    s = %{
      session: Cascode.Options.fetch!(opts, :session),
      source: source,
      path: path,
      every: opts[:every] || 2_000,
      text: opts[:text] || 0,
      untrusted: opts[:untrusted] == true,
      matches: opts[:matches] && Regex.compile!(opts[:matches], "u"),
      # of a folder: what was told of each file, and what was seen of it once
      known: %{},
      seen: %{},
      # of a file: which one it is and how far it was read; nil until it is known
      at: nil
    }

    {:ok, s, {:continue, {:begin, opts[:ledger]}}}
  end

  @impl true
  def handle_continue({:begin, ledger}, s) do
    told =
      if ledger,
        do:
          for(
            %{"entry" => %{"kind" => "event", "event" => %{"source" => source} = e}} <- Ledger.read(ledger),
            source == s.source,
            do: e
          ),
        else: []

    s = Enum.reduce(told, s, &told/2)

    # nothing is known of the file: it is followed from its end, or from its start when it is not there yet
    s =
      with nil <- s.at, {:ok, %{type: :regular} = file} <- File.stat(s.path, time: :posix) do
        %{s | at: {file.inode, file.size}}
      else
        {:error, _} -> %{s | at: {0, 0}}
        _ -> s
      end

    handle_info(:look, s)
  end

  # the id of an event says which file it was and as it was then, or how far the reading came
  defp told(%{"type" => "file.line", "id" => id}, s) do
    with [inode, at] <- String.split(id, "-"),
         {inode, ""} <- Integer.parse(inode),
         {at, ""} <- Integer.parse(at),
         do: %{s | at: {inode, at}},
         else: (_ -> s)
  end

  defp told(%{"type" => "file.removed", "subject" => name}, s), do: %{s | known: Map.delete(s.known, name)}
  defp told(%{"type" => "file." <> _, "subject" => name, "id" => id}, s), do: %{s | known: Map.put(s.known, name, id)}
  defp told(_, s), do: s

  @impl true
  def handle_info(:look, s) do
    s =
      if Source.on?(s.session, s.source) do
        case File.stat(s.path, time: :posix) do
          {:ok, %{type: :directory}} -> folder(s)
          {:ok, %{type: :regular} = file} -> lines(s, file)
          _ -> s
        end
      else
        s
      end

    Process.send_after(self(), :look, s.every)
    {:noreply, s}
  end

  def handle_info(_, s), do: {:noreply, s}

  ## A folder

  defp folder(s) do
    with {:ok, names} <- File.ls(s.path) do
      now =
        for name <-
              names
              |> Enum.sort()
              |> Enum.reject(&(String.starts_with?(&1, ".") or not String.valid?(&1)))
              |> Enum.take(@most),
            {:ok, %{type: :regular} = file} <- [File.lstat(Path.join(s.path, name), time: :posix)],
            into: %{},
            do: {name, file}

      gone = for {name, id} <- s.known, not is_map_key(now, name), do: {name, "file.removed", "removed-" <> id, nil}
      # as it is now, and was at the look before
      new =
        for {name, file} <- Enum.sort(now),
            id = id(file),
            s.known[name] != id,
            s.seen[name] == id,
            do: {name, kind(s, name), id, file}

      s = %{s | seen: Map.new(now, fn {name, file} -> {name, id(file)} end)}
      Enum.reduce_while(gone ++ new, s, &file/2)
    else
      _ -> s
    end
  end

  defp id(file), do: "#{file.inode}-#{file.size}-#{file.mtime}"
  defp kind(s, name), do: if(s.known[name], do: "file.changed", else: "file.added")

  defp file({name, type, id, file}, s) do
    data = if file, do: Map.merge(%{"bytes" => file.size}, read(s, name, file)), else: %{}
    event = %{"type" => type, "source" => s.source, "subject" => name, "id" => id, "data" => data}
    if Source.tell(s.session, event, untrusted: s.untrusted) == :ok, do: {:cont, told(event, s)}, else: {:halt, s}
  end

  # the file that was looked at and no other: a link put in its place meanwhile could lead out of the folder
  defp read(%{text: 0}, _, _), do: %{}

  defp read(s, name, seen) do
    with {:ok, io} <- :file.open(Path.join(s.path, name), [:read, :raw, :binary]) do
      try do
        with {:ok, info} <- :file.read_file_info(io),
             %{inode: inode, major_device: device} when inode == seen.inode and device == seen.major_device <-
               File.Stat.from_record(info),
             {:ok, bytes} <- :file.read(io, s.text * 4),
             text = Source.text(bytes, s.text),
             # of a picture there is no text
             true <- String.valid?(bytes) or cut?(bytes) do
          if String.contains?(text, <<0>>), do: %{}, else: %{"text" => text}
        else
          _ -> %{}
        end
      after
        :file.close(io)
      end
    else
      _ -> %{}
    end
  end

  # valid but for its last letter, which may have been cut
  defp cut?(bytes),
    do: Enum.any?(1..3, &(byte_size(bytes) >= &1 and String.valid?(binary_part(bytes, 0, byte_size(bytes) - &1))))

  ## A file

  defp lines(s, file) do
    from =
      case s.at do
        {inode, at} when inode == file.inode and at <= file.size -> at
        _ -> 0
      end

    s = %{s | at: {file.inode, from}}

    with true <- file.size > from,
         {:ok, io} <- :file.open(s.path, [:read, :raw, :binary]),
         got = :file.pread(io, from, @chunk),
         :ok = :file.close(io),
         {:ok, bytes} <- got do
      whole =
        case String.split(bytes, "\n") do
          # a line longer than what is read at once is told in parts
          [part] when byte_size(part) == @chunk -> [{part, @chunk}]
          parts -> for part <- Enum.drop(parts, -1), do: {part, byte_size(part) + 1}
        end

      Enum.reduce_while(whole, s, &line/2)
    else
      _ -> s
    end
  end

  defp line({bytes, size}, %{at: {inode, at}} = s) do
    line = bytes |> String.trim_trailing("\r") |> Source.text(if(s.text > 0, do: s.text, else: 1000))
    next = {inode, at + size}

    if String.trim(line) == "" or (s.matches && not Regex.match?(s.matches, line)) do
      {:cont, %{s | at: next}}
    else
      event = %{
        "type" => "file.line",
        "source" => s.source,
        "id" => "#{inode}-#{at + size}",
        "data" => %{"line" => line}
      }

      if Source.tell(s.session, event, untrusted: s.untrusted) == :ok, do: {:cont, %{s | at: next}}, else: {:halt, s}
    end
  end
end
