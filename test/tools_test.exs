defmodule Cascode.ToolsTest do
  use ExUnit.Case, async: true
  alias Cascode.System2.Tools

  @catalog [
    Tools.tool("run_tests", "Run the repository's tests and report failures.", %{"path" => "."}),
    Tools.tool("git_diff", "Show the changes in the working tree.", %{}),
    Tools.tool("web_fetch", "Fetch a web page and return its text.", %{"url" => "https://example.org"}),
    Tools.tool("test_coverage", "Report which lines the tests cover.", %{}),
    Tools.tool("lint", "Check code style.", %{})
  ]

  test "find_tools returns at most three matches, best first, each with its name and an example" do
    assert [%{name: "run_tests"}, %{name: "test_coverage"} | _] = found = Tools.find(@catalog, "run the tests")
    assert length(found) <= 3
    assert Enum.all?(found, &is_map(&1.example))
    assert Tools.find(@catalog, "translate a poem") == []
  end

  test "calling a tool that is not loaded points to find_tools" do
    assert Tools.not_loaded("run_tests") =~ ~s(Call find_tools with {"query": "run tests"})
  end

  test "the advertised set is the small starter set" do
    assert length(Tools.starter()) == 7
    assert "find_tools" in Enum.map(Tools.starter(), & &1.name)
  end
end
