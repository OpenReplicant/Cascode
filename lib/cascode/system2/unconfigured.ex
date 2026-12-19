defmodule Cascode.System2.Unconfigured do
  @moduledoc "The default backend until one is configured: every run fails with `:no_backend`."
  @behaviour Cascode.System2.Backend
  @impl true
  def run(_situation, _opts), do: {:error, :no_backend}
end
