defmodule CascodeWeb.Feed do
  @moduledoc """
  What the pages share: the session's turns kept in a socket's assigns (`session`, `turns`, `asking`, `now`, `up`), and where the
  other pages are (`base`, `chat`, `environment`, `environments`; nil for one that there is not). When the
  session is down, or goes down, it says so (`up` is false; nil until the page is connected) and looks again every 2 s; when it is back it subscribes again.
  """
  import Phoenix.Component, only: [assign: 2]
  alias Cascode.Session
  alias Cascode.Session.Turn

  @retry 2_000

  @doc """
  Starts from the session in the page's `session`, or the one of the environment that its address names; subscribes once the
  socket is connected. `{:none, path}` when there is none, with where to go.
  """
  def join(socket, %{"env" => name}, %{"cascode" => %{"environments" => all, "base" => base}}) do
    case List.keyfind(all, name, 0) do
      nil ->
        {:none, base}

      {name, server} ->
        own = "#{base}/#{name}"
        env = known(server)
        chat = if env && Cascode.Environment.person?(env), do: own <> "/chat"
        socket = assign(socket, chat: chat, environment: own, environments: base, env: env)
        start(socket, server, own, if(env, do: env.title, else: name))
    end
  end

  def join(socket, _params, %{"cascode" => %{"server" => server, "base" => base, "title" => title}}) do
    socket = assign(socket, chat: base && base <> "/", environment: nil, environments: nil, env: nil)
    start(socket, server, base, title)
  end

  def join(_socket, _params, _session), do: {:none, "/"}

  @doc "The environment of a session, or `nil` while it is not there."
  def known(server) do
    Session.environment(server)
  catch
    :exit, _ -> nil
  end

  defp start(socket, server, base, title) do
    socket = assign(socket, session: server, base: base, title: title, turns: [], asking: [], now: nil, up: nil)
    socket = assign(socket, pid: nil, ref: nil, retrying: false)

    if Phoenix.LiveView.connected?(socket) do
      subscribe(socket)
    else
      try do
        # nothing is heard of until the socket is open
        socket |> assign(view(Session.view(server))) |> assign(up: nil)
      catch
        :exit, _ -> socket
      end
    end
  end

  @doc "Looks at another session from now on, with none of what the one before showed."
  def move(socket, session) do
    if ref = socket.assigns.ref, do: Process.demonitor(ref, [:flush])
    subscribe(assign(socket, session: session, turns: [], asking: [], now: nil, pid: nil, ref: nil))
  end

  defp subscribe(socket) do
    case GenServer.whereis(socket.assigns.session) do
      pid when is_pid(pid) ->
        ref = Process.monitor(pid)

        try do
          assign(socket, view(Session.subscribe(pid)) ++ [pid: pid, ref: ref])
        catch
          :exit, _ ->
            Process.demonitor(ref, [:flush])
            down(socket)
        end

      _ ->
        down(socket)
    end
  end

  defp view(%{turns: turns, asking: asking, now: now}), do: [turns: turns, asking: asking, now: now, up: true]

  defp down(socket) do
    if socket.assigns.retrying, do: assign(socket, up: false), else: wait(assign(socket, up: false))
  end

  defp wait(socket) do
    Process.send_after(self(), :cascode_retry, @retry)
    assign(socket, retrying: true)
  end

  @doc "Handles what a page's `handle_info/2` is sent: the session's changes, its going down and the retry."
  def info({Session, pid, change}, %{assigns: %{pid: pid}} = socket), do: {:noreply, change(socket, change)}

  def info({:DOWN, ref, _, _, _}, %{assigns: %{ref: ref}} = socket), do: {:noreply, down(assign(socket, ref: nil))}
  def info(:cascode_retry, socket), do: {:noreply, subscribe(assign(socket, retrying: false))}
  def info(_other, socket), do: {:noreply, socket}

  defp change(socket, {:turn, turn}) do
    turns = socket.assigns.turns

    if Enum.any?(turns, &(&1.id == turn.id)),
      do: assign(socket, turns: Enum.map(turns, &if(&1.id == turn.id, do: turn, else: &1))),
      else: assign(socket, turns: turns ++ [turn])
  end

  defp change(socket, {:asking, calls}), do: assign(socket, asking: calls)
  defp change(socket, {:now, things}), do: assign(socket, now: things)
  # what other sources sent and still waits is not of the conversation, and stays
  defp change(socket, :new),
    do: assign(socket, turns: Enum.reject(socket.assigns.turns, &(Turn.person?(&1) or Turn.ended?(&1))), asking: [])

  @doc "Calls the session with `fun`; a session that is not there is said so and looked for again."
  def call(socket, fun) do
    fun.(socket.assigns.session)
    {:noreply, socket}
  catch
    :exit, _ -> {:noreply, down(assign(socket, up: false))}
  end

  @doc "A person's word on a turn, from the buttons."
  def rate(socket, %{"turn" => id, "good" => good}) do
    case Integer.parse(id) do
      {id, ""} -> call(socket, &Session.rate(&1, id, good == "true"))
      _ -> {:noreply, socket}
    end
  end
end
