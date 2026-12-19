defmodule Cascode.System2.Backend do
  @moduledoc "What a System 2 backend does: decide one situation, or say why it could not."
  @callback run(situation :: map, opts :: keyword) :: {:ok, %{required(String.t()) => term}} | {:error, term}
end
