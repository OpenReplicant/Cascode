defmodule Cascode.System2.Cognee do
  @moduledoc """
  Cognee as System 2's memory, over its HTTP API (`/api/v1/recall` and `/api/v1/remember`): as tools the model calls,
  and as steps that happen without its asking.

      memory = [url: "http://127.0.0.1:8096", dataset: "assistant", api_key: key]
      system2 = {Cascode.Tier.System2, recall: Cognee.recall(memory), note: Cognee.note(memory),
                 remind: Cognee.remind(memory), ...}
      {:ok, loop} = Cascode.new(ledger_path: path, tiers: [system2], hooks: Cognee.keep(memory))

  `recall` and `remind` ask for the context a question finds (`only_context`), so Cognee answers without calling a model
  of its own. `note` and `keep` return once Cognee has taken the text in; extraction goes on in the background.
  """

  alias Cascode.{HTTP, JSON}

  @said_chars 3000

  @doc "Options: `:url`, `:dataset`, `:api_key`, `:top_k` (default 8)."
  def recall(opts), do: search(opts, %{"top_k" => opts[:top_k] || 8}, "Nothing in memory about that.")

  @doc "For `:remind`: the passages nearest to a message, with nothing around them. Options as `recall/1`'s; `:top_k` is 3."
  def remind(opts), do: search(opts, %{"search_type" => "CHUNKS", "top_k" => opts[:top_k] || 3}, "")

  defp search(opts, how, nothing) do
    fn query ->
      body = Map.merge(%{"query" => query, "datasets" => [opts[:dataset]], "only_context" => true}, how)

      case post(opts, "/api/v1/recall", "application/json", JSON.encode!(body)) do
        {:ok, answer} ->
          items = for item <- List.wrap(answer), text = text(item), text != "", do: text
          {:ok, if(items == [], do: nothing, else: Enum.join(items, "\n\n"))}

        # the dataset is made by the first thing remembered
        {:error, "Memory answered 404" <> why = reason} ->
          if why =~ "DatasetNotFoundError", do: {:ok, nothing}, else: {:error, reason}

        error ->
          error
      end
    end
  end

  @doc "Options: `:url`, `:dataset`, `:api_key`."
  def note(opts), do: fn text -> with {:ok, _} <- remember(opts, [text]), do: {:ok, "Noted."} end

  @doc """
  Hooks for a loop that remembers what was said: each answer of System 2, with the input's `"text"`, once the loop has
  been idle for a while, so that extraction does not slow the next answer. An answer whose outcome has the `"result"`
  `"bad"` by then is left out. That is all an outcome does here, and the text does not hold it.

  Options: `note/1`'s, `:idle` (ms, default 300,000) and `:person` (who writes, default `"The person"`). The process
  behind the hooks is linked to the caller and holds what waits in memory: what was said just before a stop is in the
  ledger only.
  """
  def keep(opts) do
    opts = Keyword.merge([idle: 300_000, person: "The person"], opts)
    pid = spawn_link(fn -> keep(opts, %{}, :infinity) end)
    for event <- ~w(UserPromptSubmit PostDecision PostOutcome), do: {event, pid}
  end

  defp keep(opts, said, wait) do
    receive do
      {:cascode, %{"event" => "UserPromptSubmit"}} ->
        keep(opts, said, :infinity)

      {:cascode, %{"event" => "PostDecision"} = decision} ->
        keep(opts, Map.merge(said, exchange(decision, opts[:person])), opts[:idle])

      {:cascode, %{"event" => "PostOutcome", "decision" => seq, "outcome" => %{"result" => "bad"}}} ->
        keep(opts, Map.delete(said, seq), wait)

      {:cascode, _} ->
        keep(opts, said, wait)
    after
      wait ->
        texts = for {_, text} <- Enum.sort(said), do: text

        # what Cognee did not take waits for the next quiet time
        case texts != [] && remember(opts, texts) do
          {:error, _} -> keep(opts, said, opts[:idle])
          _ -> keep(opts, %{}, :infinity)
        end
    end
  end

  defp exchange(%{"seq" => seq, "input" => %{"text" => asked}, "by" => %{"text" => answer}, "action" => action}, person)
       when is_binary(action) and is_binary(asked),
       do: %{seq => "On #{now()} #{person} wrote: #{cut(asked)}\nThe assistant answered: #{cut(answer)}"}

  defp exchange(_, _person), do: %{}

  defp now, do: Calendar.strftime(DateTime.utc_now(), "%Y-%m-%d %H:%M UTC")

  defp cut(text),
    do: if(String.length(text) > @said_chars, do: String.slice(text, 0, @said_chars) <> " [cut]", else: text)

  defp remember(opts, texts) do
    bound = "cascode" <> Base.encode16(:crypto.strong_rand_bytes(12), case: :lower)
    fields = [{"datasetName", Keyword.fetch!(opts, :dataset)}, {"run_in_background", "true"}]

    form =
      for {name, value} <- Enum.map(texts, &{"raw_data", &1}) ++ fields,
          do: ["--", bound, "\r\ncontent-disposition: form-data; name=\"", name, "\"\r\n\r\n", value, "\r\n"]

    post(opts, "/api/v1/remember", "multipart/form-data; boundary=" <> bound, [form, "--", bound, "--\r\n"])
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
