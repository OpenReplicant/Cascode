defmodule Cascode.Proxy.Templates.HTTP do
  @moduledoc """
  An HTTP service. Endpoint: `%{url: "http://host:port", health_path: "/health", timeout_ms: 2_000}`.
  A probe is a GET of the health path that must answer 2xx. A forwarded request is
  `%{method: :get | :post, path: "/v1/...", body: binary, headers: [{name, value}]}` and comes back as
  `{:ok, %{status: code, body: binary}}`. Uses OTP's `:httpc`, so it needs no dependency.
  """
  @behaviour Cascode.Proxy.Template

  @impl true
  def connect(%{url: url} = endpoint) do
    case URI.parse(url) do
      %URI{scheme: scheme, host: host} when scheme in ["http", "https"] and is_binary(host) ->
        {:ok,
         Map.merge(%{health_path: "/health", timeout_ms: 2_000}, %{endpoint | url: String.trim_trailing(url, "/")})}

      _ ->
        {:error, {:bad_url, url}}
    end
  end

  def connect(endpoint), do: {:error, {:no_url, endpoint}}

  @impl true
  def probe(conn) do
    case forward(conn, %{method: :get, path: conn.health_path}) do
      {:ok, %{status: code}} when code in 200..299 -> :ok
      {:ok, %{status: code}} -> {:error, {:status, code}}
      {:error, _} = e -> e
    end
  end

  @impl true
  def forward(conn, %{method: method, path: path} = req) do
    url = String.to_charlist(conn.url <> path)
    headers = for {k, v} <- Map.get(req, :headers, []), do: {String.to_charlist(k), String.to_charlist(v)}
    http_opts = [timeout: conn.timeout_ms, connect_timeout: conn.timeout_ms]

    request =
      case method do
        :get -> {url, headers}
        _ -> {url, headers, ~c"application/json", Map.get(req, :body, "")}
      end

    case :httpc.request(method, request, http_opts, body_format: :binary) do
      {:ok, {{_, status, _}, _headers, body}} -> {:ok, %{status: status, body: body}}
      {:error, reason} -> {:error, reason}
    end
  end
end
