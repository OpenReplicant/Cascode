defmodule Cascode.System2.ContextManager do
  @moduledoc """
  The hook between the loop and the model's context: it may rewrite a System 2 request before the backend sees it
  (shrink used tool results, keep a scratchpad, pin a prefix, recall from memory). The context-manager cell the
  plan describes plugs in here; the default passes the request through unchanged.
  """
  @callback prepare(request :: map, config :: Cascode.Config.t()) :: map
end

defmodule Cascode.System2.ContextManager.Passthrough do
  @moduledoc "The default context manager: no change."
  @behaviour Cascode.System2.ContextManager
  @impl true
  def prepare(request, _config), do: request
end
