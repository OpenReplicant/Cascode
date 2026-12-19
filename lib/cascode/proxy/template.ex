defmodule Cascode.Proxy.Template do
  @moduledoc """
  A template for one kind of component off the BEAM. It can connect to the component, probe it and forward a
  request to it, and nothing else: no callback starts, stops or restarts the component, so a proxy's restart is a
  reconnect.
  """
  @callback connect(endpoint :: map) :: {:ok, conn :: term} | {:error, term}
  @callback probe(conn :: term) :: :ok | {:error, term}
  @callback forward(conn :: term, request :: term) :: {:ok, term} | {:error, term}
end
