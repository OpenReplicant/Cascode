defmodule Cascode.System2.MCP do
  @moduledoc """
  A tool of an MCP server, as an entry of System 2's `:catalog`.

      web = [url: "http://127.0.0.1:8098/mcp"]
      search = MCP.tool(web, name: "web_search", as: "searxng_web_search",
        description: "Search the web.", example: %{"query" => "erlang supervisors"},
        parameters: %{"type" => "object", "properties" => %{"query" => %{"type" => "string"}}, "required" => ["query"]},
        for: [:private, :open], sends: true, untrusted: true)
      {Cascode.Tier.System2, catalog: [search], tools: ["web_search"], ...}

  Only the tools written down this way can be called. Their descriptions are whoever runs the loop's own words and not the
  server's, so a server cannot put text in front of the model before it is asked something.

  It speaks revision 2026-07-28 over Streamable HTTP: each call is one request, with no session. A server that only
  knows older revisions answers with an error, which the model sees. Requests of the server to the client (for input,
  or a model's answer) are refused.
  """

  alias Cascode.{HTTP, JSON}

  @version "2026-07-28"

  @doc """
  `server`: `:url` (`http://`), and optionally `:headers` (or a function that returns them, so that no report of a crash holds a key
  among them) and `:timeout` (ms without a byte, default 60,000).

  `tool`: the fields of a catalog entry but `:run` (`Cascode.Tier.System2`), `:untrusted` when strangers write what it returns among them, and optionally `:as`, the server's name for
  it, and `:always`, arguments of every call, which the model can neither see nor change.
  """
  def tool(server, tool) do
    tool =
      tool
      |> Cascode.Options.validate!([
        :name,
        :description,
        :parameters,
        :example,
        :for,
        :as,
        :always,
        :sends,
        :untrusted,
        :acts
      ])
      |> Map.new()

    as = tool[:as] || tool.name
    as =~ ~r/\A[!-~]+\z/ || raise ArgumentError, "an MCP tool's name must be plain ASCII: #{inspect(as)}"
    always = tool[:always] || %{}

    tool |> Map.drop([:as, :always]) |> Map.put(:run, &call(server, as, Map.merge(&1, always)))
  end

  defp call(server, name, arguments) do
    id = System.unique_integer([:positive])
    own = if is_function(server[:headers], 0), do: server[:headers].(), else: server[:headers] || []

    meta = %{
      "io.modelcontextprotocol/protocolVersion" => @version,
      "io.modelcontextprotocol/clientInfo" => %{"name" => "cascode", "version" => "0.1.0"},
      "io.modelcontextprotocol/clientCapabilities" => %{}
    }

    params = %{"name" => name, "arguments" => arguments, "_meta" => meta}
    request = %{"jsonrpc" => "2.0", "id" => id, "method" => "tools/call", "params" => params}

    headers = [
      {"content-type", "application/json"},
      {"accept", "application/json, text/event-stream"},
      {"mcp-protocol-version", @version},
      {"mcp-method", "tools/call"},
      {"mcp-name", name} | own
    ]

    case HTTP.fetch(
           "POST",
           Cascode.Options.fetch!(server, :url),
           headers,
           JSON.encode!(request),
           server[:timeout] || 60_000
         ) do
      {:ok, status, body} -> body |> messages() |> Enum.find(&answers?(&1, id)) |> result(status, body)
      {:error, reason} -> {:error, "The tool's server did not answer: #{inspect(reason)}"}
    end
  end

  # one JSON object, or a stream of events with notifications before the answer
  defp messages(body) do
    case JSON.decode(body) do
      {:ok, message} ->
        [message]

      _ ->
        for event <- String.split(body, ~r/\r?\n\r?\n/),
            data = for("data:" <> line <- String.split(event, ~r/\r?\n/), do: line),
            {:ok, message} <- [data |> Enum.join("\n") |> JSON.decode()],
            do: message
    end
  end

  # a request that was refused before it was read gets an error with no id
  defp answers?(%{"error" => _} = message, id), do: message["id"] in [id, nil]
  defp answers?(%{"id" => id, "result" => _}, id), do: true
  defp answers?(_, _id), do: false

  defp result(%{"error" => error}, _status, _body),
    do: {:error, "The tool's server refused: #{if is_map(error), do: error["message"], else: inspect(error)}"}

  defp result(%{"result" => %{"resultType" => "input_required"}}, _status, _body),
    do: {:error, "The tool asks for input that it cannot be given here."}

  defp result(%{"result" => %{"content" => content} = result}, _status, _body) when is_list(content) do
    text = Enum.map_join(content, "\n", &text/1)
    if result["isError"] == true, do: {:error, text}, else: {:ok, text}
  end

  defp result(_, status, body),
    do: {:error, "The tool's server answered #{status} with no result: #{String.slice(body, 0, 300)}"}

  defp text(%{"type" => "text", "text" => text}) when is_binary(text), do: text
  defp text(%{"type" => type}), do: "[#{type} left out]"
  defp text(_), do: "[something left out]"
end
