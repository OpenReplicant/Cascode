defmodule Cascode.System2.Cognee do
  @moduledoc """
  Cognee behind System 2's `recall` and `note`, over its HTTP API (`/api/v1/recall` and `/api/v1/remember`).

      memory = [url: "http://127.0.0.1:8096", dataset: "assistant", api_key: key]
      {Cascode.Tier.System2, recall: Cognee.recall(memory), note: Cognee.note(memory), ...}

  `recall` asks for the context a question finds (`only_context`), so Cognee answers without calling a model of its own.
  `note` returns once Cognee has taken the text in; extraction goes on in the background.
  """

  alias Cascode.{HTTP, JSON}

  @doc "Options: `:url`, `:dataset`, `:api_key`, `:top_k` (default 8)."
  def recall(opts) do
    fn query ->
      body = %{
        "query" => query,
        "datasets" => [Keyword.fetch!(opts, :dataset)],
        "only_context" => true,
        "top_k" => opts[:top_k] || 8
      }

      with {:ok, answer} <- post(opts, "/api/v1/recall", "application/json", JSON.encode!(body)) do
        items = for item <- List.wrap(answer), text = text(item), text != "", do: text
        {:ok, if(items == [], do: "Nothing in memory about that.", else: Enum.join(items, "\n\n"))}
      end
    end
  end

  @doc "Options: `:url`, `:dataset`, `:api_key`."
  def note(opts) do
    fn text ->
      bound = "cascode" <> Base.encode16(:crypto.strong_rand_bytes(12), case: :lower)
      fields = [{"raw_data", text}, {"datasetName", Keyword.fetch!(opts, :dataset)}, {"run_in_background", "true"}]

      form =
        for {name, value} <- fields,
            do: ["--", bound, "\r\ncontent-disposition: form-data; name=\"", name, "\"\r\n\r\n", value, "\r\n"]

      with {:ok, _} <-
             post(opts, "/api/v1/remember", "multipart/form-data; boundary=" <> bound, [form, "--", bound, "--\r\n"]),
           do: {:ok, "Noted."}
    end
  end

  defp post(opts, path, type, body) do
    key = if opts[:api_key], do: [{"x-api-key", opts[:api_key]}], else: []

    case HTTP.fetch("POST", Keyword.fetch!(opts, :url) <> path, [{"content-type", type} | key], body) do
      {:ok, status, body} when status in 200..299 -> JSON.decode(body)
      {:ok, status, body} -> {:error, "Memory answered #{status}: #{String.slice(body, 0, 300)}"}
      {:error, reason} -> {:error, "Memory did not answer: #{inspect(reason)}"}
    end
  end

  defp text(%{"text" => text}) when is_binary(text), do: text
  defp text(text) when is_binary(text), do: text
  defp text(item), do: JSON.encode!(item)
end
