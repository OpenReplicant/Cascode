defmodule Cascode.MixProject do
  use Mix.Project

  # Elixir 1.14 on OTP 25 is the floor: it is what Ubuntu 24.04 ships, and CI runs it beside a current pair.
  # No dependencies yet, so the tests build and run with no network (OTP's inets serves the HTTP proxy template).
  def project do
    [
      app: :cascode,
      version: "0.1.0",
      elixir: "~> 1.14",
      elixirc_paths: elixirc_paths(Mix.env()),
      start_permanent: Mix.env() == :prod,
      deps: [],
      aliases: [test: "test --no-start"]
    ]
  end

  def application do
    [extra_applications: [:logger, :inets], mod: {Cascode.Application, []}]
  end

  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_), do: ["lib"]
end
