defmodule Cascode.MixProject do
  use Mix.Project

  # Developed and tested on one pair, Elixir 1.18.4 on OTP 27.3.4 (.github/workflows/elixir.yml).
  # No dependencies, so the tests build and run with no network.
  def project do
    [
      app: :cascode,
      version: "0.1.0",
      elixir: "~> 1.18",
      elixirc_paths: elixirc_paths(Mix.env()),
      deps: []
    ]
  end

  # a library: nothing starts on its own
  def application, do: [extra_applications: [:logger, :crypto]]

  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_), do: ["lib"]
end
