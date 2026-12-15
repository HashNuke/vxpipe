defmodule Vxpipe.Calls.MixProject do
  use Mix.Project

  def project do
    [
      app: :vxpipe_calls,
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
    [extra_applications: [:crypto, :logger], mod: {Vxpipe.Calls.Application, []}]
  end

  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_env), do: ["lib"]

  defp deps do
    [
      {:decimal, "~> 3.1 and >= 3.1.2", override: true},
      # Skip the Lynx Lake alias for plain tests. bin/verify-lynx builds the prover.
      {:lynx, "~> 0.2.0",
       only: :test,
       compile:
         "MIX_ENV=test mix do compile.erlang + compile.elixir + compile.app && ln -sfn _build/test/lib/lynx/ebin ebin"},
      {:jason, "~> 1.4"},
      {:vxpipe_agent_runtime, in_umbrella: true},
      {:vxpipe_call_engine, in_umbrella: true},
      {:vxpipe_mcp, in_umbrella: true},
      {:vxpipe_providers, in_umbrella: true},
      {:vxpipe_identity, in_umbrella: true}
    ]
  end
end
