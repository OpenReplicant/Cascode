defmodule Cascode.Proxy.Templates.ModelProvider do
  @moduledoc """
  An OpenAI-compatible model server or gateway (the local llama.cpp server, Bifrost): an HTTP service whose health
  probe is `GET /v1/models` unless the endpoint names another path. Bifrost already gates model calls, so its proxy
  stays an observer; the template still allows the other roles.
  """
  @behaviour Cascode.Proxy.Template
  alias Cascode.Proxy.Templates.HTTP

  @impl true
  def connect(endpoint), do: HTTP.connect(Map.put_new(endpoint, :health_path, "/v1/models"))

  @impl true
  defdelegate probe(conn), to: HTTP

  @impl true
  defdelegate forward(conn, request), to: HTTP
end
