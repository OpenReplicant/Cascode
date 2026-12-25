defmodule CascodeWeb.MixProject do
  use Mix.Project

  # Elixir 1.18.4 on OTP 27.3.4, the pair Cascode is developed on.
  def project do
    [
      app: :cascode_web,
      version: "0.1.0",
      description: "Pages for a Cascode session: the chat, its decisions and each run's steps.",
      source_url: "https://github.com/OpenReplicant/Cascode",
      elixir: "~> 1.18",
      elixirc_paths: elixirc_paths(Mix.env()),
      start_permanent: Mix.env() == :prod,
      # new versions are taken when a week old, by when most that were tampered with have been found; HEX_COOLDOWN=0d (or 3d, 2w) sets another wait
      hex: [cooldown: "7d"],
      deps: [
        # the repository's root. From git, take this package with `subdir: "web"`: `sparse:` would leave the root out
        {:cascode, path: ".."},
        {:phoenix, "1.8.19"},
        {:phoenix_live_view, "1.2.18"},
        {:phoenix_html, "4.4.0"},
        {:bandit, "1.16.0"},
        {:lazy_html, "0.1.17", only: :test}
      ],
      package: [licenses: ["MIT"], links: %{"GitHub" => "https://github.com/OpenReplicant/Cascode"}],
      docs: [main: "readme", extras: ["README.md"]]
    ]
  end

  # a library: nothing starts on its own
  def application, do: [extra_applications: [:logger | if(Mix.env() == :test, do: [:inets], else: [])]]

  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_), do: ["lib"]
end
