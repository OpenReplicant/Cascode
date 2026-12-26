defmodule Cascode.Decision.LinearTest do
  use ExUnit.Case, async: true
  alias Cascode.{HTTP, JSON, Decision}
  alias Cascode.Decision.Linear

  @contract %{"question" => "?", "input" => ["text"], "allowedAnswers" => ["answer", "lookup"], "right_when" => "?"}

  # a point for a text: "x,y"
  defp embed(text), do: {:ok, text |> String.split(",") |> Enum.map(&String.to_float/1)}
  defp example(x, y, output), do: %{"input" => %{"text" => "#{x},#{y}"}, "output" => output, "source" => "written"}

  # two groups on either side of a line, and between them a stretch where the label is a coin's
  defp examples(n) do
    :rand.seed(:exsss, {1, 2, 3})
    side = fn at, output -> for _ <- 1..n, do: example(at + :rand.uniform() * 0.4, 1.0, output) end

    between =
      for i <- 1..div(n, 2), do: example(-0.1 + :rand.uniform() * 0.2, 1.0, Enum.at(["answer", "lookup"], rem(i, 2)))

    side.(-1.0, "answer") ++ side.(0.6, "lookup") ++ between
  end

  defp ask(implementation, text), do: "q" |> Decision.new!(@contract, implementation) |> Decision.ask(%{"text" => text})

  test "examples alone make an implementation: sure on each side, not sure between, and the same each time" do
    {:ok, implementation} = Linear.fit(examples(60), embed: &embed/1, target: 0.95)
    assert {"lookup", %{"by" => "linear-" <> _, "scores" => s}} = ask(implementation, "0.9,1.0")
    assert_in_delta s["lookup"] + s["answer"], 1, 1.0e-9
    assert {"answer", _} = ask(implementation, "-0.9,1.0")
    assert {nil, %{"scores" => _}} = ask(implementation, "0.0,1.0")
    {:ok, again} = Linear.fit(examples(60), embed: &embed/1, target: 0.95)
    assert Keyword.delete(again, :run) == Keyword.delete(implementation, :run)
  end

  test "it is the logistic regression it says: at the optimum the weights are the pull of the errors" do
    rows = examples(20)
    {:ok, implementation} = Linear.fit(rows, embed: &embed/1, strength: 3.0)
    score = fn text -> with {:ok, s} <- implementation[:run].(%{"text" => text}), do: s["lookup"] end

    unit = fn text ->
      with {:ok, [x, y]} <- embed(text), do: [x / :math.sqrt(x * x + y * y), y / :math.sqrt(x * x + y * y), 1.0]
    end

    logit = fn p -> :math.log(p / (1 - p)) end

    # w = C * sum((y - p) * x), which only the minimum of |w|²/2 + C * loss meets
    errors =
      for e <- rows, t = e["input"]["text"], do: {if(e["output"] == "lookup", do: 1, else: 0) - score.(t), unit.(t)}

    w = for i <- 0..2, do: 3.0 * (errors |> Enum.map(fn {e, x} -> e * Enum.at(x, i) end) |> Enum.sum())

    for t <- ["0.9,1.0", "0.1,1.0", "-0.7,1.0"] do
      assert_in_delta logit.(score.(t)), unit.(t) |> Enum.zip(w) |> Enum.map(fn {a, b} -> a * b end) |> Enum.sum(), 0.01
    end
  end

  test "too few examples give no cuts, so it never answers; one output, or no embedder, give no implementation" do
    {:ok, implementation} = Linear.fit(examples(8), embed: &embed/1)
    assert implementation[:cuts] == %{}
    assert {nil, _} = ask(implementation, "0.9,1.0")
    assert {:error, _} = Linear.fit([example(1.0, 1.0, "lookup")], embed: &embed/1)
    assert {:error, "down"} = Linear.fit(examples(8), embed: fn _ -> {:error, "down"} end)
  end

  test "the embedder is an OpenAI-compatible server, and what it does wrong is an error" do
    me = self()

    {pid, port} =
      HTTP.serve(fn request, socket ->
        send(me, {request.path, request.headers["authorization"], JSON.decode!(request.body)})

        case JSON.decode!(request.body)["input"] do
          "busy" -> HTTP.respond(socket, 503, [], "")
          "odd" -> HTTP.respond(socket, 200, [], "{}")
          _ -> HTTP.respond(socket, 200, [], ~s({"data": [{"embedding": [0.5, 1]}]}))
        end
      end)

    embed = Linear.embedder("http://127.0.0.1:#{port}/v1", model: "m", api_key: "k")
    assert embed.("hi") == {:ok, [0.5, 1]}
    assert_received {"/v1/embeddings", "Bearer k", %{"input" => "hi", "model" => "m"}}
    assert {:error, "the embedder answered 503"} = embed.("busy")
    assert {:error, "the embedder gave no vector"} = embed.("odd")
    HTTP.stop(pid)
    assert {:error, "the embedder did not answer" <> _} = embed.("hi")
  end
end
