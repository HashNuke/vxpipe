defmodule Vxpipe.Console.MixProject do
  use Mix.Project

  def project do
    [
      app: :vxpipe_console,
      version: File.read!(Path.expand("../../VERSION", __DIR__)) |> String.trim(),
      build_path: "../../_build",
      config_path: "../../config/config.exs",
      deps_path: "../../deps",
      lockfile: "../../mix.lock",
      elixir: "~> 1.19",
      elixirc_paths: elixirc_paths(Mix.env()),
      start_permanent: Mix.env() == :prod,
      listeners: [Phoenix.CodeReloader],
      deps: deps()
    ]
  end

  def application do
    [
      mod: {Vxpipe.Console.Application, []},
      extra_applications: [:logger, :runtime_tools]
    ]
  end

  defp elixirc_paths(:test),
    do: ["lib", "test/support", Path.expand("../../examples/data_requests/lib", __DIR__)]

  defp elixirc_paths(_env), do: ["lib"]

  defp deps do
    [
      {:decimal, "~> 3.1 and >= 3.1.2", override: true},
      {:bandit, "~> 1.15"},
      {:esbuild, "~> 0.10", runtime: Mix.env() == :dev},
      # Skip the Lynx Lake alias for plain tests. bin/verify-lynx builds the prover.
      {:lynx, "~> 0.2.0",
       only: :test,
       compile:
         "MIX_ENV=test mix do compile.erlang + compile.elixir + compile.app && ln -sfn _build/test/lib/lynx/ebin ebin"},
      {:lazy_html, "~> 0.1", only: :test},
      {:jsv, "~> 0.26 and >= 0.26.2"},
      {:phoenix, "~> 1.8"},
      {:phoenix_live_dashboard, "~> 0.9.1"},
      {:phoenix_live_reload, "~> 1.6", only: :dev},
      {:phoenix_live_view, "~> 1.1"},
      {:phoenix_pubsub, "~> 2.1"},
      {:req, "~> 0.7.4"},
      {:telemetry, "~> 1.3"},
      {:vxpipe_agent_runtime, in_umbrella: true},
      {:vxpipe_artifacts, in_umbrella: true},
      {:vxpipe_calls, in_umbrella: true},
      {:vxpipe_gateway, in_umbrella: true},
      {:vxpipe_identity, in_umbrella: true},
      {:vxpipe_mcp, in_umbrella: true},
      {:vxpipe_persistence, in_umbrella: true},
      {:vxpipe_providers, in_umbrella: true}
    ]
  end
end
