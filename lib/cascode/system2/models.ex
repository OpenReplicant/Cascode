defmodule Cascode.System2.Models do
  @moduledoc "The models that the gateway has for the key of a loop, as `GET /models` of OpenAI's API lists them."
  alias Cascode.{HTTP, JSON}
  alias Cascode.System2.Recipes

  @timeout 15_000

  @doc """
  `{:ok, [%{"id", "local", "may", "does", "free"}]}`, those of this machine first: `opts` are System 2's, checked, and `private` says whether the task
  is. A gateway may give a key for private tasks fewer, so both keys are asked for their list where there are two.

  `"does"` is `"chat"`, or `"decide"` for a model that only picks one of what it is given. The gateway's list tells it by `architecture`, as OpenRouter's
  does; where it does not, the name has to: one with `decision` or `decider` in it decides. One that the list says writes no text and decides nothing
  (embeddings, pictures, speech) is left out. `"free"`: the list says that it costs nothing.
  """
  def list(opts, private) do
    keys = Enum.uniq([opts.api_key, opts.private_key])
    asked = keys |> Enum.map(&Task.async(fn -> ask(opts.gateway, &1) end)) |> Task.await_many(@timeout + 5_000)

    case for({:ok, some} <- asked, m <- some, uniq: true, do: m) do
      [] ->
        Enum.find(asked, {:error, "the gateway lists no models"}, &match?({:error, _}, &1))

      models ->
        about = fn %{"id" => id} = m ->
          Map.merge(m, %{
            "local" => Recipes.local?(id, opts.local),
            "may" => Recipes.refuse(%{"model" => id}, %{opts | private: private}) == nil
          })
        end

        {:ok, models |> Enum.uniq_by(& &1["id"]) |> Enum.map(about) |> Enum.sort_by(&{not &1["local"], &1["id"]})}
    end
  end

  defp ask(gateway, key) do
    headers = if key, do: [{"authorization", "Bearer " <> key}], else: []

    with {:ok, 200, body} <- HTTP.fetch("GET", String.trim_trailing(gateway, "/") <> "/models", headers, "", @timeout),
         {:ok, %{"data" => data}} when is_list(data) <- JSON.decode(body) do
      {:ok,
       for(
         %{"id" => id} = m <- data,
         is_binary(id),
         does = does(m),
         do: %{"id" => id, "does" => does, "free" => free?(m)}
       )}
    else
      {:ok, status, _} -> {:error, "the gateway answered #{status}"}
      {:error, why} -> {:error, "the gateway: " <> HTTP.why(why)}
      _ -> {:error, "the gateway's answer is not a list of models"}
    end
  end

  defp does(%{"architecture" => %{"output_modalities" => [_ | _] = gives}}) do
    cond do
      "text" in gives -> "chat"
      "decisions" in gives -> "decide"
      true -> nil
    end
  end

  defp does(%{"id" => id}), do: if(id =~ ~r/decision|decider/i, do: "decide", else: "chat")

  defp free?(%{"pricing" => %{"prompt" => a, "completion" => b}}), do: nothing?(a) and nothing?(b)
  defp free?(_), do: false

  defp nothing?(price), do: match?({n, ""} when n == 0, Float.parse(to_string(price)))
end
