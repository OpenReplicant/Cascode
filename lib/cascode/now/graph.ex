defmodule Cascode.Now.Graph do
  @moduledoc """
  What the picture of now (`Cascode.Now`) asks of a graph. `Cascode.Now.Graphboard` asks Graphboard; another graph is
  another module with these functions (`graph: MyGraph` among the options). Each gets all the options of `Cascode.Now`, is only read
  from, and returns `{:error, why}`, a text without a secret in it, when there is no answer. A call that takes too long is ended from
  outside.

  A thing is `%{id:, name:, type:, board:}`, with a `:title` when it has one. `board` is the id of the part of the graph it
  belongs to, by which a private thing is known.
  """
  @type thing :: Cascode.Now.Activation.thing()
  @type opts :: keyword

  @doc "The known things that a text names."
  @callback named(opts, text :: String.t()) :: {:ok, [thing]} | {:error, String.t()}

  @doc "What thing `id` is linked to, each with how much of its activation the link passes on (0 to 1)."
  @callback links(opts, id :: String.t()) :: {:ok, [{thing, spread :: number}]} | {:error, String.t()}

  @doc "The things with these ids, with their titles; those that are not there are left out."
  @callback things(opts, ids :: [String.t()]) :: {:ok, [thing]} | {:error, String.t()}

  @doc "What is known of thing `id`, as text with its sources, in at most `max` characters; `\"\"` when it does not fit."
  @callback view(opts, id :: String.t(), max :: pos_integer) :: {:ok, String.t()} | {:error, String.t()}

  @doc """
  What changed after `cursor`, and the next cursor; waits up to `ms` when nothing did. With `nil`, no change and the cursor
  of this moment. A change is `{:changed, thing}` or `{:removed, id}`.
  """
  @callback changes(opts, cursor :: String.t() | nil, ms :: non_neg_integer) ::
              {:ok, [{:changed, thing} | {:removed, String.t()}], String.t()} | {:error, String.t()}

  @doc "The boards there are, `%{name => id}`."
  @callback boards(opts) :: {:ok, %{String.t() => String.t()}} | {:error, String.t()}
end
