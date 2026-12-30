defmodule Cascode.Parameter do
  @moduledoc """
  A number that shapes what a program does, with its name, how far it may go and what it means, beside the code that uses it:

      defmodule MyAgent.Memory do
        use Cascode.Parameter
        parameter :halflife, 60, 5..600, "seconds in which what is on its mind fades by half"
        def fades(seconds), do: :math.pow(0.5, seconds / param(:halflife))
      end

  It can be changed while the program runs (`set/3`), and a settings file can say so from the start (`load/2`). `all/1` lists them, for a page or a program that tries values. What nobody set
  has the value in the code. A value may be a map of numbers; the range is then for each of them.

  A choice that rests on being sure enough is made with `enough?(:sure, p)` in place of `p >= param(:sure)`: whoever asked with `on_choice/1` is told of it, and with what came of
  those choices `Cascode.Learn` can say whether another number would have done better.
  """

  defmacro __using__(_) do
    quote do
      import Cascode.Parameter, only: [parameter: 4, param: 1, enough?: 2]
      Module.register_attribute(__MODULE__, :cascode_parameters, accumulate: true)
      @before_compile Cascode.Parameter
    end
  end

  @doc "Says that there is one: its name, the value, the range (`5..600`, or `{0.0, 1.0}`) and what it means."
  defmacro parameter(name, value, range, about) do
    quote bind_quoted: [name: name, value: value, range: range, about: about] do
      {least, most} = Cascode.Parameter.ends(range)
      p = %{name: name, value: value, least: least, most: most, about: about}

      with {:error, why} <- Cascode.Parameter.fits(p, value),
           do: raise(ArgumentError, "#{inspect(__MODULE__)}: #{name}: #{why}")

      @cascode_parameters p
    end
  end

  @doc "The value of a parameter of this module; not in a guard."
  defmacro param(name) do
    p =
      __CALLER__.module
      |> Module.get_attribute(:cascode_parameters)
      |> List.wrap()
      |> Enum.find(&(&1.name == name))

    p ||
      raise CompileError,
        file: __CALLER__.file,
        line: __CALLER__.line,
        description: "there is no parameter #{name} above"

    quote do: Cascode.Parameter.get(__MODULE__, unquote(name), unquote(Macro.escape(p.value)))
  end

  @doc "Whether `p` reaches the parameter, told to `on_choice/1`."
  defmacro enough?(name, p) do
    quote do: Cascode.Parameter.chosen(__MODULE__, unquote(name), unquote(p), param(unquote(name)))
  end

  defmacro __before_compile__(env) do
    all = env.module |> Module.get_attribute(:cascode_parameters) |> Enum.reverse()

    quote do
      @doc false
      def __parameters__, do: unquote(Macro.escape(all))
    end
  end

  @doc "`fun` is called with `%{module, name, sure, bar, did}` for each `enough?/2`, in the process that chooses. `nil`: nobody is told."
  def on_choice(nil), do: :persistent_term.erase({__MODULE__, :on_choice}) && :ok
  def on_choice(fun) when is_function(fun, 1), do: :persistent_term.put({__MODULE__, :on_choice}, fun)

  @doc false
  def chosen(module, name, sure, bar) do
    if fun = :persistent_term.get({__MODULE__, :on_choice}, nil),
      do: fun.(%{module: module, name: name, sure: sure, bar: bar, did: sure >= bar})

    sure >= bar
  end

  @doc false
  def get(module, name, otherwise), do: :persistent_term.get({__MODULE__, module, name}, otherwise)

  @doc "The parameters of a module as they are written, each `%{name, value, least, most, about}`."
  def of(module) do
    if Code.ensure_loaded?(module) and function_exported?(module, :__parameters__, 0),
      do: module.__parameters__(),
      else: []
  end

  @doc "Those of an application, `[%{module, now, name, value, least, most, about}]`."
  def all(app) do
    for module <- Application.spec(app, :modules) || [],
        p <- of(module),
        do: Map.merge(p, %{module: module, now: get(module, p.name, p.value)})
  end

  @doc "What it is now, or nil."
  def now(module, name), do: with(%{} = p <- find(module, name), do: get(module, name, p.value))

  @doc "Sets it from now on, for as long as the program runs: `:ok` or `{:error, why}`. Of a map only the numbers that are given change."
  @spec set(module, atom, term) :: :ok | {:error, String.t()}
  def set(module, name, value) do
    with %{} = p <- find(module, name) || {:error, "#{inspect(module)} has no parameter #{name}"},
         now = get(module, name, p.value),
         value = if(is_map(value) and is_map(now), do: Map.merge(now, value), else: value),
         :ok <- fits(p, value),
         do: :persistent_term.put({__MODULE__, module, name}, value)
  end

  @doc "As it is in the code."
  def reset(module, name) do
    :persistent_term.erase({__MODULE__, module, name})
    :ok
  end

  @doc ~S"""
  Sets those that a settings file names, `%{"MyAgent.Memory.halflife" => 90}`, of an application. Gives what is wrong, `[{name, why}]`; those are left as they were.
  """
  def load(app, %{} = settings) do
    known = Map.new(all(app), &{"#{inspect(&1.module)}.#{&1.name}", &1})

    for {name, value} <- settings,
        p = known[name] || :none,
        {:error, why} <- [
          if(p == :none, do: {:error, "there is no such parameter"}, else: set(p.module, p.name, value))
        ],
        do: {name, why}
  end

  defp find(module, name), do: Enum.find(of(module), &(&1.name == name))

  @doc false
  def ends(a..b//1), do: {a, b}
  def ends({a, b}), do: {a, b}

  @doc false
  def fits(%{value: %{} = was} = p, %{} = value) do
    case Map.keys(value) -- Map.keys(was) do
      [] -> Enum.find_value(value, :ok, fn {_, v} -> with(:ok <- within(p, v), do: nil) end)
      [k | _] -> {:error, "it has no #{k}"}
    end
  end

  def fits(%{value: was}, value) when is_map(was) or is_map(value), do: {:error, "it is of another form"}
  def fits(%{value: was}, value) when is_integer(was) and not is_integer(value), do: {:error, "it is a whole number"}
  def fits(p, value), do: within(p, value)

  defp within(%{least: a, most: b}, v) when is_number(v) and v >= a and v <= b, do: :ok
  defp within(%{least: a, most: b}, _), do: {:error, "it goes from #{a} to #{b}"}
end
