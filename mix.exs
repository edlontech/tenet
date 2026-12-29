defmodule Tenet.MixProject do
  use Mix.Project

  def project do
    [
      app: :tenet,
      version: "0.1.0",
      elixir: "~> 1.20",
      description:
        "Check event sequences in ExUnit with contracts, replay, and optional Quint models.",
      start_permanent: Mix.env() == :prod,
      elixirc_paths: if(Mix.env() == :test, do: ["lib", "test/support"], else: ["lib"]),
      tenet_targets: targets(Mix.env()),
      docs: docs(),
      package: [
        licenses: ["MIT"],
        links: %{"GitHub" => "https://github.com/edlontech/tenet"},
        files:
          ~W(lib .formatter.exs mix.exs README.md LICENSE guides quint usage-rules.md usage-rules/skills),
        exclude_patterns: [~r/_test\.qnt$/]
      ],
      dialyzer: [plt_add_apps: [:ex_unit, :mix]],
      deps: deps()
    ]
  end

  defp docs do
    guides = ~W(
      guides/getting-started.md
      guides/contracts-and-replay.md
      guides/observing-fixtures.md
      guides/quint-checker.md
      guides/model-checking.md
      guides/choreo.md
      guides/discovery-and-challenge.md
      guides/mix-tasks.md
      guides/exploration-and-regressions.md
    )

    [
      main: "readme",
      extras: [{"README.md", title: "Overview"} | guides],
      groups_for_extras: [Guides: guides],
      assets: %{"guides" => "guides"},
      groups_for_modules: [
        "Public API": [
          Tenet,
          Tenet.Assertions,
          Tenet.Contract,
          Tenet.Adapter,
          Tenet.ModelChecking.Report
        ],
        Quint: [Tenet.Quint, Tenet.Quint.CLI, Tenet.Quint.Discovery]
      ]
    ]
  end

  defp targets(:test), do: %{"lifecycle" => Tenet.LifecycleTarget, "broken" => Tenet.BrokenTarget}
  defp targets(_), do: %{}

  def application do
    [
      extra_applications: [:logger, :crypto]
    ]
  end

  # Run "mix help deps" to learn about dependencies.
  defp deps do
    [
      {:assert_eventually, "~> 1.0", only: :test},
      {:credo, "~> 1.7", only: [:dev, :test], runtime: false},
      {:dialyxir, "~> 1.4", only: [:dev, :test], runtime: false},
      {:doctor, "~> 0.22", only: :dev},
      {:erlexec, "~> 2.7"},
      {:ex_check, "~> 0.16", only: [:dev, :test], runtime: false},
      {:ex_doc, "~> 0.34", only: :dev, runtime: false},
      {:mimic, "~> 2.0", only: :test},
      {:mix_audit, ">= 0.0.0", only: [:dev, :test], runtime: false},
      {:oeditus_credo, "~> 0.8", only: [:dev], runtime: false},
      {:recode, "~> 0.8", only: [:dev, :test], runtime: false},
      {:splode, "~> 0.3"},
      {:sobelow, "~> 0.20", only: [:dev, :test], runtime: false, warn_if_outdated: true},
      {:telemetry, "~> 1.3"}
    ]
  end
end
