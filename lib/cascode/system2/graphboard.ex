defmodule Cascode.System2.Graphboard do
  @moduledoc """
  Graphboard as System 2's memory, over its HTTP API: the same four as `Cascode.System2.Cognee` has, so that one can stand in for the other.

      memory = [url: "http://127.0.0.1:8120", key: fn -> File.read!(path) end, board: "conversations", name: "assistant"]
      system2 = {Cascode.Tier.System2, recall: Graphboard.recall(memory), note: Graphboard.note(memory),
                 remind: Graphboard.remind(memory), ...}
      {:ok, loop} = Cascode.new(ledger_path: path, tiers: [system2], hooks: Graphboard.keep(memory))

  Options of all: `:url`, `:key` (or a function that returns it, so that no report of a crash holds it) and `:board`, where what was said is
  kept; `:boards`, where to look (default: only there); `:name`, whose memory it is, which begins the
  key of each thing it writes; `:timeout` (ms, default 10,000), how long the graph may take; and `:ranking`, how it ranks, for whoever compares
  (a map; Graphboard's `Graphboard.Graph.recall/3` says what of).

  An exchange is a `Turn` with the words as its document, under the decision's number in the ledger. Graphboard's own reader of a ledger
  (`bin/graphboard-load URL ledger FILE NAME PERSON`) names and writes it the same, so what was said just before a stop can be read from
  there, and reading it again adds nothing twice.
  """

  alias Cascode.{HTTP, JSON}
  alias Cascode.System2.Keep

  @doc "For `:recall`: the passages that fit best, `:per_document` (default 1) of an exchange. Option `:top_k` (default 10), how many."
  def recall(opts), do: search(opts, opts[:top_k] || 10, "Nothing in memory about that.")

  @doc "For `:remind`: the passages nearest to a message. Options as `recall/1`'s; `:top_k` is 4."
  def remind(opts), do: search(opts, opts[:top_k] || 4, "")

  defp search(opts, limit, nothing) do
    fn query ->
      boards = opts[:boards] || [Keyword.fetch!(opts, :board)]

      body = %{query: query, boards: boards, limit: limit, per_document: opts[:per_document] || 1}
      body = if opts[:ranking], do: Map.put(body, :ranking, opts[:ranking]), else: body

      with {:ok, %{"passages" => passages}} <- post(opts, "recall", body),
           do: {:ok, if(passages == [], do: nothing, else: Enum.map_join(passages, "\n\n", &passage/1))}
    end
  end

  # where it is from, since a piece from the middle of what was said does not say so itself
  defp passage(%{"text" => text} = p) do
    from = for v <- [p["said_at"] && String.slice(p["said_at"], 0, 10), p["title"]], v not in [nil, ""], do: v
    if from == [], do: text, else: "[#{Enum.join(from, ", ")}]\n#{text}"
  end

  @doc "For `:note`: a document of its own, under what it says, so the same note twice is one."
  def note(opts) do
    fn text ->
      key = :crypto.hash(:sha256, text) |> Base.encode16(case: :lower) |> binary_part(0, 16)
      now = DateTime.to_iso8601(DateTime.utc_now())
      document = %{uri: "note:#{name(opts)}/#{key}", title: title(text), text: text, said_at: now}
      with {:ok, _} <- add(opts, %{documents: [document]}), do: {:ok, "Noted."}
    end
  end

  @doc "Hooks for a loop that remembers what was said (`Cascode.System2.Keep`, whose options these are too). An answer called bad later is forgotten."
  def keep(opts) do
    Keep.hooks(
      opts,
      fn turns ->
        add(opts, %{
          nodes: for(t <- turns, do: %{type: "Turn", key: key(opts, t.seq), name: title(t.asked)}),
          documents:
            for(
              t <- turns,
              do: %{
                uri: "ledger:" <> key(opts, t.seq),
                title: title(t.asked),
                text: t.text,
                about: ["Turn", key(opts, t.seq)],
                said_at: DateTime.to_iso8601(t.at)
              }
            )
        })
      end,
      fn seq ->
        what = %{nodes: [["Turn", key(opts, seq)]], documents: ["ledger:" <> key(opts, seq)]}

        case post(opts, "forget", Map.put(what, :board, opts[:board])) do
          # the board is made by the first thing remembered
          {:error, "Memory answered 404" <> _} -> :ok
          answer -> answer
        end
      end
    )
  end

  defp key(opts, seq), do: "#{name(opts)}/#{seq}"
  defp name(opts), do: opts[:name] || "assistant"
  defp title(text), do: text |> String.split() |> Enum.join(" ") |> String.slice(0, 80)

  defp add(opts, what),
    do: post(opts, "add", Map.merge(what, %{board: Keyword.fetch!(opts, :board), origin: "conversation"}))

  defp post(opts, path, body) do
    key = if is_function(opts[:key], 0), do: opts[:key].(), else: opts[:key]
    headers = [{"content-type", "application/json"} | if(key, do: [{"authorization", "Bearer #{key}"}], else: [])]

    case HTTP.fetch(
           "POST",
           "#{Keyword.fetch!(opts, :url)}/api/#{path}",
           headers,
           JSON.encode!(body),
           opts[:timeout] || 10_000
         ) do
      {:ok, 200, body} -> JSON.decode(body)
      {:ok, status, body} -> {:error, "Memory answered #{status}: #{String.slice(body, 0, 300)}"}
      {:error, reason} -> {:error, "Memory did not answer: #{inspect(reason)}"}
    end
  end
end
