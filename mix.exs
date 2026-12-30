defmodule Cascode.MixProject do
  use Mix.Project

  # Developed and tested on one pair, Elixir 1.18.4 on OTP 27.3.4 (.github/workflows/elixir.yml).
  # No dependencies, so the tests build and run with no network.
  def project do
    [
      app: :cascode,
      version: "0.1.0",
      description: "An agent loop: cheap answers first, a language model last, every decision in a ledger.",
      source_url: "https://github.com/OpenReplicant/Cascode",
      elixir: "~> 1.18",
      elixirc_paths: elixirc_paths(Mix.env()),
      deps: [],
      package: [
        licenses: ["MIT"],
        links: %{"GitHub" => "https://github.com/OpenReplicant/Cascode"},
        files:
          ~w(lib priv examples docs/guide.md docs/environments.md docs/claude-server.md docs/between.md cascade-skills/standard.md mix.exs README.md CHANGELOG.md LICENSE)
      ],
      docs: [
        main: "readme",
        extras: [
          "README.md",
          "docs/guide.md",
          "docs/environments.md",
          "docs/claude-server.md",
          "docs/between.md",
          "cascade-skills/standard.md",
          "CHANGELOG.md"
        ]
      ]
    ]
  end

  # a library: nothing starts on its own
  def application, do: [extra_applications: [:logger, :crypto, :ssl]]

  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_), do: ["lib"]
end
