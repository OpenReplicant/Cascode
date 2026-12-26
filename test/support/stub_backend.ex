defmodule Cascode.StubBackend do
  @moduledoc false
  # starts test/support/stub_agent.exs as a System 2 backend
  def launch(run, opts) do
    ebin = Cascode |> :code.which() |> to_string() |> Path.dirname()

    env = %{
      "HOME" => run.home,
      "STUB_URL" => run.model_url,
      "STUB_TOKEN" => run.token,
      "STUB_MODE" => opts[:mode] || ""
    }

    program = %{cmd: "elixir", args: ["-pa", ebin, Path.expand("test/support/stub_agent.exs")], env: env}
    # as an agent that has a model of its own; the stub's is the run's all the same, so only its report is tried
    if opts[:for],
      do: Map.merge(program, %{for: opts[:for], session: %{"_meta" => %{"steps" => run.steps}}}),
      else: program
  end
end

defmodule Cascode.StubGateway do
  @moduledoc false
  # a model server that says what it is told to, one reply a request, and keeps the requests
  alias Cascode.{HTTP, JSON}

  # `cascode_` is what a program puts before the names of our tools; the loop in Elixir has them as they are
  def start(replies, backend \\ nil) do
    replies = if backend == Cascode.System2.Loop, do: Enum.map(replies, &plain/1), else: replies
    {:ok, agent} = Agent.start_link(fn -> {replies, []} end)

    {_, port} =
      HTTP.serve(fn
        %{method: "GET", path: "/v1/models"} = request, socket ->
          ids =
            if request.headers["authorization"] == "Bearer local-key",
              do: ~w(local/q),
              else: ~w(cloud/haiku local/small local/q)

          HTTP.respond(socket, 200, [], JSON.encode!(%{"data" => for(id <- ids, do: %{"id" => id})}))

        request, socket ->
          seen = Map.put(JSON.decode!(request.body), "key", request.headers["authorization"])
          passes = request.headers["x-bf-passthrough-extra-params"]
          seen = if passes, do: Map.put(seen, "passes", passes), else: seen

          reply =
            Agent.get_and_update(agent, fn
              {[last], requests} -> {last, {[last], requests ++ [seen]}}
              {[reply | rest], requests} -> {reply, {rest, requests ++ [seen]}}
            end)

          answer(reply, socket)
      end)

    {"http://127.0.0.1:#{port}/v1", fn -> agent |> Agent.get(&elem(&1, 1)) end}
  end

  defp plain({name, %{} = args}), do: {String.replace_prefix(name, "cascode_", ""), args}
  defp plain(calls) when is_list(calls), do: Enum.map(calls, &plain/1)
  defp plain(reply), do: reply

  defp answer(:hang, _socket), do: Process.sleep(:infinity)
  defp answer({:status, status}, socket), do: HTTP.respond(socket, status, [], "no")

  # the calls at once, the end of the reply later
  defp answer({:slow, reply}, socket), do: answer(reply, socket, 300)
  defp answer(reply, socket), do: answer(reply, socket, 0)

  defp answer(reply, socket, pause) do
    HTTP.start(socket, 200, [{"content-type", "text/event-stream"}])
    {text, calls} = if is_binary(reply), do: {reply, []}, else: {"", List.wrap(reply)}
    event(socket, %{"choices" => [%{"delta" => %{"role" => "assistant", "reasoning_content" => "let me think"}}]})
    if text != "", do: event(socket, %{"choices" => [%{"delta" => %{"content" => text}}]})

    for {{name, args}, i} <- Enum.with_index(calls) do
      {a, b} = args |> JSON.encode!() |> String.split_at(3)
      first = %{"index" => i, "id" => "x", "function" => %{"name" => name, "arguments" => a}}
      event(socket, %{"choices" => [%{"delta" => %{"tool_calls" => [first]}}]})

      event(socket, %{
        "choices" => [%{"delta" => %{"tool_calls" => [%{"index" => i, "function" => %{"arguments" => b}}]}}]
      })
    end

    Process.sleep(pause)
    finish = if calls == [], do: "stop", else: "tool_calls"
    event(socket, %{"choices" => [%{"delta" => %{}, "finish_reason" => finish}]})
    event(socket, %{"choices" => [], "usage" => %{"prompt_tokens" => 100, "completion_tokens" => 10}})
    HTTP.chunk(socket, "data: [DONE]\n\n")
  end

  defp event(socket, event), do: HTTP.chunk(socket, ["data: ", JSON.encode!(event), "\n\n"])
end
