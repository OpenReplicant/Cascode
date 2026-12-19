defmodule Cascode.Placement do
  @moduledoc """
  The one function that decides where a cell runs, and the `:via` names every cell is addressed by.

  Cells and proxies start only through `start/3` and are reached only through `via/1`, never by a raw pid, so the
  backend behind this module can change from one node (`Cascode.Placement.Local`: OTP's Registry and
  DynamicSupervisor) to several (`:syn` or Horde) by configuration, with no change to cell code.
  """

  @typedoc "A cell's name: any term, usually a string or a tuple such as `{:proxy, \"bifrost\"}`."
  @type name :: term

  @callback child_specs() :: [Supervisor.child_spec()]
  @callback via(name) :: GenServer.name()
  @callback start_child(Supervisor.child_spec()) :: DynamicSupervisor.on_start_child()
  @callback stop(name) :: :ok | {:error, :not_found}
  @callback whereis(name) :: pid | nil
  @callback names() :: [name]
  @doc "Optional: called once at application start, before the tree, for state that must outlive any restart."
  @callback create_book() :: term
  @optional_callbacks create_book: 0

  @doc "The configured backend."
  def backend, do: Application.fetch_env!(:cascode, :placement)

  @doc "The processes the backend needs in the supervision tree."
  def child_specs, do: backend().child_specs()

  @doc "The `:via` name for `name`."
  def via(name), do: backend().via(name)

  @doc """
  Starts `module` as the cell `name`. `module` must export `start_link(via_name, arg)`, as `Cascode.Cell.Server`
  and `Cascode.Proxy` do. The cell is permanent: killed, it is restarted under the same name.
  """
  def start(name, module, arg) do
    spec = %{id: name, start: {module, :start_link, [via(name), arg]}, restart: :permanent}
    backend().start_child(spec)
  end

  @doc "Stops the cell `name` for good (it is not restarted)."
  def stop(name), do: backend().stop(name)

  @doc "The pid behind `name` right now, or nil."
  def whereis(name), do: backend().whereis(name)

  @doc "Every placed cell's name."
  def names, do: backend().names()
end
