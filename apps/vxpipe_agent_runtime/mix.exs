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
      {:jsv, "~> 0.22"},
      {:plug, "~> 1.20", only: :test},
      {:bandit, "~> 1.12", only: :test},
      {:llm_db, "~> 2026.9"},
      {:req_llm, "~> 1.29"}
    ]
  end

  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_env), do: ["lib"]
end
