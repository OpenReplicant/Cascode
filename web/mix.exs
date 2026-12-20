defmodule CascodeWeb.MixProject do
  use Mix.Project

  # Elixir 1.18.4 on OTP 27.3.4, the pair Cascode is developed on.
  def project do
    [
      app: :cascode_web,
      version: "0.1.0",
      elixir: "~> 1.18",
      elixirc_paths: elixirc_paths(Mix.env()),
      start_permanent: Mix.env() == :prod,
      deps: [
        {:cascode, path: ".."},
        {:phoenix, "1.8.19"},
        {:phoenix_live_view, "1.2.18"},
        {:phoenix_html, "4.4.0"},
        {:bandit, "1.16.0"},
        {:lazy_html, "0.1.17", only: :test}
      ]
    ]
  end

  # a library: nothing starts on its own
  def application, do: [extra_applications: [:logger | if(Mix.env() == :test, do: [:inets], else: [])]]

  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_), do: ["lib"]
end
