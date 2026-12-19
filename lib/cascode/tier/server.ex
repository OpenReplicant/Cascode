defmodule Cascode.Tier.Server do
  @moduledoc "Runs one tier module as a process under its Cascode instance."
  use GenServer

  def start_link({instance, module, opts}) do
    GenServer.start_link(__MODULE__, {instance, module, opts}, name: Cascode.Tier.server_name(instance, module))
  end

  def decide(instance, module, input), do: GenServer.call(Cascode.Tier.server_name(instance, module), {:decide, input})

  def learn(instance, module, input, action, source) do
    GenServer.call(Cascode.Tier.server_name(instance, module), {:learn, input, action, source})
  end

  @impl true
  def init({instance, module, opts}) do
    {:ok, state} = module.init(opts, instance)
    {:ok, {module, state}}
  end

  @impl true
  def handle_call({:decide, input}, _from, {m, state}), do: {:reply, m.decide(input, state), {m, state}}

  def handle_call({:learn, input, action, source}, _from, {m, state}) do
    if function_exported?(m, :learn, 4) do
      {:ok, state} = m.learn(input, action, source, state)
      {:reply, :ok, {m, state}}
    else
      {:reply, :ok, {m, state}}
    end
  end
end
