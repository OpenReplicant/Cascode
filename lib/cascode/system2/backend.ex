defmodule Cascode.System2.Backend do
  @moduledoc """
  What a System 2 backend does: take a request (`%{input, tools, context}`) and answer with an action, or say why
  it could not. `"steps"`, if given, lists what it did (tool calls and their results), for the ledger's skill
  candidates.
  """
  @callback run(request :: %{input: map, tools: [map], context: list}, opts :: keyword) ::
              {:ok, %{required(String.t()) => term}} | {:error, term}
end
