defmodule Cascode.RecipesTest do
  # recipes, profiles and the privacy limit: what reaches the gateway, seen from the gateway
  use ExUnit.Case, async: true, parameterize: [%{backend: Cascode.System2.Loop}, %{backend: Cascode.StubBackend}]

  alias Cascode.{JSON, Ledger, StubGateway}
  alias Cascode.System2.Recipes
  alias Cascode.Tier.{ExactCache, System2}

  @both %{"local only" => "local-llm/small", "cheapest" => "nim/small", "best quality" => "nim/big"}
  @table %{
    "local" => ["local-llm"],
    "profile" => "best quality",
    "prices" => %{"nim/big" => %{"in" => 1.0, "out" => 10.0}},
    "classes" => %{
      "quick answer" => %{"models" => @both, "tools" => [], "steps" => 2},
      "coding" => %{"models" => @both, "tools" => ["read", "delegate", "ledger"], "request" => %{"temperature" => 0}},
      "outside" => %{"models" => Map.delete(@both, "local only")}
    }
  }
  @profiles Map.keys(@both)

  setup do
    dir = Path.join(System.tmp_dir!(), "recipes-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    File.write!(Path.join(dir, "a.txt"), "the code is 7421\n")
    on_exit(fn -> File.rm_rf!(dir) end)
    %{dir: dir, path: Path.join(dir, "ledger.jsonl")}
  end

  defp decide(ctx, replies, opts, input) do
    {gateway, requests} = StubGateway.start(replies, ctx.backend)
    keys = [api_key: "any-key", private_key: "local-key"]
    helper = %{"helper" => [class: "quick answer"]}

    base =
      [
        gateway: gateway,
        recipes: @table,
        workspace: ctx.dir,
        delegates: helper,
        folder: ctx.dir,
        backend: {ctx.backend, []}
      ] ++ keys

    {:ok, loop} = Cascode.new(ledger_path: ctx.path, tiers: [{ExactCache, []}, {System2, Keyword.merge(base, opts)}])
    {decision, loop} = Cascode.decide(loop, Map.merge(%{"text" => "What is the code?"}, input))
    Cascode.close(loop)
    assert {:ok, _} = Ledger.verify(ctx.path)
    {decision, for(%{"entry" => e} <- Ledger.read(ctx.path), do: e), requests.()}
  end

  defp sent(requests), do: requests |> Enum.map(&{&1["model"], &1["key"]}) |> Enum.uniq()
  defp tools(request), do: for(t <- request["tools"] || [], do: String.trim_leading(t["function"]["name"], "cascode_"))
  defp result(request), do: Enum.find_value(Enum.reverse(request["messages"]), &(&1["role"] == "tool" && &1["content"]))
  defp reason(entries), do: List.last(for %{"kind" => "run_end"} = e <- entries, do: e["reason"])

  test "under every profile, a private task and its sub-agents only reach a local model, with the local key", ctx do
    delegate = {"cascode_delegate", %{"agent" => "helper", "brief" => "Find the code."}}

    for profile <- @profiles, label <- [%{"private" => true}, %{}, %{"private" => "no"}] do
      opts = [profile: profile, delegates: %{"helper" => [class: "quick answer"]}]
      input = Map.put(label, "class", "coding")
      {decision, entries, requests} = decide(ctx, [delegate, "7421", "It is 7421."], opts, input)
      assert decision["tier"] == "system2"
      assert length(requests) == 3
      assert sent(requests) == [{"local-llm/small", "Bearer local-key"}]
      assert Enum.all?(entries, &(&1["kind"] != "run" or &1["private"]))
    end
  end

  test "the check on the way out refuses whatever chose the model", ctx do
    private = %{"private" => true}

    for {opts, input} <- [
          {[recipes: nil, local: ["local-llm"], model: "nim/big"], private},
          {[recipes: nil, model: "local-llm/small"], private},
          {[model: "nim/big"], private},
          {[model: "nim/big"], %{}},
          {[model: "local-llmx/big"], private},
          {[request: %{"model" => "nim/big"}, model: "local-llm/small"], private},
          {[request: %{"fallbacks" => ["nim/big"]}, model: "local-llm/small"], private},
          {[model: "nim/big", profile: "local only"], %{"private" => false}}
        ] do
      {decision, entries, requests} = decide(ctx, ["Done."], opts, input)
      assert {decision["tier"], requests} == {"abstain", []}
      assert reason(entries) =~ "may not use"
    end
  end

  test "a sub-agent of a private task may not go outside either", ctx do
    call = {"cascode_delegate", %{"agent" => "helper", "brief" => "Find the code."}}

    for helper <- [[model: "nim/big"], [class: "outside"]] do
      opts = [delegates: %{"helper" => helper}]
      {_, _, requests} = decide(ctx, [call, "I cannot."], opts, %{"class" => "coding"})
      assert sent(requests) == [{"local-llm/small", "Bearer local-key"}]
      assert result(List.last(requests)) =~ ~r/may not use nim\/big|no local only recipe/
    end

    for own <- [[private: false], [gateway: "http://127.0.0.1:1/v1"], [local: ["nim"]], [unmarked: :open]] do
      assert_raise ArgumentError, ~r/a delegate may not set/, fn ->
        decide(ctx, ["Done."], [delegates: %{"helper" => own}], %{"class" => "coding"})
      end
    end
  end

  test "a task that is not private gets its class's recipe for the profile, and the ledger says which", ctx do
    open = %{"private" => false, "class" => "coding"}
    {decision, entries, [request]} = decide(ctx, ["Done."], [], open)
    assert sent([request]) == [{"nim/big", "Bearer any-key"}]
    assert request["temperature"] == 0
    assert tools(request) == ["delegate", "ledger"]
    refute JSON.encode!(request["messages"]) =~ "private"

    assert %{"class" => "coding", "profile" => "best quality", "model" => "nim/big", "private" => false} = hd(entries)
    assert %{"cost" => cost, "tokens" => 110} = Enum.find(entries, &(&1["kind"] == "run_end"))
    assert_in_delta cost, 0.0002, 1.0e-9
    assert %{"class" => "coding", "profile" => "best quality", "cost" => ^cost, "tokens" => 110} = decision["by"]

    for {profile, model} <- @both do
      {_, _, requests} = decide(ctx, ["Done."], [profile: profile], open)
      assert [{^model, _}] = sent(requests)
    end

    # a recipe without tools has none, and calling one anyway gets nothing
    {_, _, [first, second]} =
      decide(ctx, [{"cascode_read", %{"path" => "a.txt"}}, "Done."], [], %{"class" => "quick answer"})

    assert tools(first) == []
    refute JSON.encode!(second) =~ "7421"
  end

  test "what is not marked is private, unless the option says it is open", ctx do
    {_, _, requests} = decide(ctx, ["Done."], [unmarked: :open], %{"class" => "coding"})
    assert [{"nim/big", _}] = sent(requests)
    {_, _, requests} = decide(ctx, ["Done."], [unmarked: :open], %{"class" => "coding", "private" => true})
    assert [{"local-llm/small", _}] = sent(requests)
  end

  test "a task that is not private gets no source that may hold private data", ctx do
    tool = fn name, tasks ->
      run = fn _ -> {:ok, "ran"} end
      %{name: name, description: "a page", parameters: %{}, example: %{}, for: tasks, run: run}
    end

    memory = fn _ -> {:ok, "the owner's secret"} end
    catalog = [tool.("mail", [:private]), tool.("web", [:open])]
    opts = [recipes: nil, local: ["local-llm"], model: "local-llm/small", recall: memory, catalog: catalog]
    look = [{"cascode_find_tools", %{"query" => "page"}}, {"cascode_read", %{"path" => "a.txt"}}, "Done."]

    {_, _, [first, second, third]} = decide(ctx, look, opts, %{"private" => false})
    refute "recall" in tools(first)
    assert result(second) =~ "web: a page"
    refute result(second) =~ "mail"
    assert result(third) =~ "read is not loaded"

    {_, _, [first, second, third]} = decide(ctx, look, opts, %{})
    assert "recall" in tools(first)
    assert result(second) =~ "mail: a page"
    refute result(second) =~ "web"
    assert result(third) =~ "7421"

    {_, _, [first, _, third]} = decide(ctx, look, [open: [:workspace, :recall]] ++ opts, %{"private" => false})
    assert "recall" in tools(first)
    assert result(third) =~ "7421"
  end

  test "a task that is not private sees nothing in the ledger from a private one", ctx do
    {_, _, _} = decide(ctx, ["The pin is 99."], [], %{"class" => "coding", "text" => "my pin"})
    open = %{"class" => "coding", "private" => false, "text" => "the weather"}
    {_, _, _} = decide(ctx, ["It rains."], [], open)

    asks = [{"cascode_ledger", %{}} | for(n <- 1..5, do: {"cascode_ledger", %{"seq" => n}})] ++ ["Done."]
    {_, _, requests} = decide(ctx, asks, [], %{open | "text" => "what do you know"})
    assert result(Enum.at(requests, 1)) =~ "the weather"
    refute JSON.encode!(requests) =~ ~r/pin/

    {_, _, requests} = decide(ctx, asks, [], %{"class" => "coding", "text" => "what do you know"})
    assert JSON.encode!(requests) =~ "The pin is 99."
  end

  test "no recipe for a class is a reason to abstain", ctx do
    for {input, why} <- [
          {%{"class" => "cooking"}, "no recipe for the class"},
          {%{"class" => "outside"}, "no local only recipe"},
          {%{}, "no class"}
        ] do
      {decision, entries, requests} = decide(ctx, ["Done."], [], input)
      assert {decision["tier"], requests} == {"abstain", []}
      assert reason(entries) =~ why
      assert decision["by"]["reason"] =~ why
    end
  end

  test "a decision says what it took, its sub-agents included", ctx do
    call = {"cascode_delegate", %{"agent" => "helper", "brief" => "Find the code."}}
    opts = [delegates: %{"helper" => [class: "quick answer"]}]
    open = %{"class" => "coding", "private" => false}
    {decision, entries, _} = decide(ctx, [call, "7421", "It is 7421."], opts, open)
    [sub, top] = for %{"kind" => "run_end"} = e <- entries, do: e
    assert {sub["steps"], top["steps"], decision["by"]["steps"]} == {1, 2, 3}
    assert decision["by"]["tokens"] == sub["tokens"] + top["tokens"]
    assert_in_delta decision["by"]["cost"], sub["cost"] + top["cost"], 1.0e-9
    assert decision["by"]["ms"] == top["ms"]
  end

  test "a table or an option that would break the limit is refused when the loop starts", ctx do
    leak = put_in(@table, ["classes", "coding", "models", "local only"], "nim/big")
    assert_raise ArgumentError, ~r/not local/, fn -> Recipes.load!(leak) end

    assert_raise ArgumentError, ~r/unknown settings: tool/, fn ->
      Recipes.load!(put_in(@table, ["classes", "coding", "tool"], []))
    end

    assert_raise ArgumentError, ~r/private_key/, fn -> decide(ctx, ["Done."], [private_key: nil], %{}) end
    tool = %{name: "x", description: "", parameters: %{}, example: %{}, run: & &1}
    assert_raise ArgumentError, ~r/which tasks/, fn -> decide(ctx, ["Done."], [catalog: [tool]], %{}) end

    file = Path.join(ctx.dir, "recipes.json")
    File.write!(file, JSON.encode!(@table))
    assert Recipes.load!(file) == @table
  end
end
