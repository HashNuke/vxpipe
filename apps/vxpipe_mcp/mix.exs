defmodule Vxpipe.MCP.MixProject do
  use Mix.Project

  def project do
    [
      app: :vxpipe_mcp,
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
      extra_applications: [:logger],
      mod: {Vxpipe.MCP.Application, []}
    ]
  end

  defp deps do
    [
      {:bandit, "~> 1.12", only: :test},
      {:cowlib, "~> 2.20"},
      {:mcp_house,
       git: "https://github.com/HashNuke/mcp_house.git",
       ref: "8d676104cfc39d346a9eb24297a51d85de68a380"},
      {:ex_mcp,
       git: "https://github.com/HashNuke/ex_mcp.git",
       ref: "6d5360c329a9e97fbf058bb0849bfc31bb0c9634"},
      {:jason, "~> 1.4"},
      {:jose, "~> 1.11"},
      {:jsv, "~> 0.26 and >= 0.26.2"},
      {:mint, "~> 1.0"},
      {:plug, "~> 1.20"},
      {:telemetry, "~> 1.3"}
    ]
  end

  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_env), do: ["lib"]
end
