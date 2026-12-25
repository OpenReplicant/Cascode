defmodule Cascode.System2.Models do
  @moduledoc "The models that the gateway has for the key of a loop, as `GET /models` of OpenAI's API lists them."
  alias Cascode.{HTTP, JSON}
  alias Cascode.System2.Recipes

  @timeout 15_000

  @doc """
  `{:ok, [%{"id", "local", "may"}]}`, those of this machine first: `opts` are System 2's, checked, and `private` says whether the task is. A
  gateway may give a key for private tasks fewer, so both keys are asked for their list where there are two.
  """
  def list(opts, private) do
    keys = Enum.uniq([opts.api_key, opts.private_key])
    asked = keys |> Enum.map(&Task.async(fn -> ask(opts.gateway, &1) end)) |> Task.await_many(@timeout + 5_000)

    case for({:ok, ids} <- asked, id <- ids, uniq: true, do: id) do
      [] ->
        Enum.find(asked, {:error, "the gateway lists no models"}, &match?({:error, _}, &1))

      ids ->
        about = fn id ->
          local = Recipes.local?(id, opts.local)
          %{"id" => id, "local" => local, "may" => Recipes.refuse(%{"model" => id}, %{opts | private: private}) == nil}
        end

        {:ok, ids |> Enum.map(about) |> Enum.sort_by(&{not &1["local"], &1["id"]})}
    end
  end

  defp ask(gateway, key) do
    headers = if key, do: [{"authorization", "Bearer " <> key}], else: []

    with {:ok, 200, body} <- HTTP.fetch("GET", String.trim_trailing(gateway, "/") <> "/models", headers, "", @timeout),
         {:ok, %{"data" => data}} when is_list(data) <- JSON.decode(body) do
      {:ok, for(%{"id" => id} <- data, is_binary(id), do: id)}
    else
      {:ok, status, _} -> {:error, "the gateway answered #{status}"}
      {:error, why} -> {:error, "the gateway: " <> HTTP.why(why)}
      _ -> {:error, "the gateway's answer is not a list of models"}
    end
  end
end
