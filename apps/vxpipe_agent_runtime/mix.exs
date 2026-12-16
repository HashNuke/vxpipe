defmodule Vxpipe.AgentRuntime.MixProject do
  use Mix.Project

  def project do
    [
      app: :vxpipe_agent_runtime,
      version: File.read!(Path.expand("../../VERSION", __DIR__)) |> String.trim(),
      build_path: "../../_build",
      config_path: "../../config/config.exs",
      deps_path: "../../deps",
      lockfile: "../../mix.lock",
      elixir: "~> 1.19",
      elixirc_paths: elixirc_paths(Mix.env()),
      start_permanent: Mix.env() == :prod,
      deps: deps()
    ]
  end

  def application do
    [
      extra_applications: [:crypto, :logger],
      mod: {Vxpipe.AgentRuntime.Application, []}
    ]
  end

  defp deps do
    [
      {:vxpipe_providers, in_umbrella: true, only: :test},
      {:jason, "~> 1.4"},
      {:jsv, "~> 0.26 and >= 0.26.2"},
      {:plug, "~> 1.20", only: :test},
      {:bandit, "~> 1.15", only: :test},
      # Skip the Lynx Lake alias for plain tests. bin/verify-lynx builds the prover.
      {:lynx, "~> 0.2.0",
       only: :test,
       compile:
         "MIX_ENV=test mix do compile.erlang + compile.elixir + compile.app && ln -sfn _build/test/lib/lynx/ebin ebin"},
      {:llm_db, "~> 2026.11.4"},
      {:req, "~> 0.7.4"},
      {:req_llm, "1.31.0"}
    ]
  end

  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_env), do: ["lib"]
end
