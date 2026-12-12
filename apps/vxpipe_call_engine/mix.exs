defmodule Vxpipe.CallEngine.MixProject do
  use Mix.Project

  def project do
    [
      app: :vxpipe_call_engine,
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

  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_env), do: ["lib"]

  # Run "mix help compile.app" to learn about applications.
  def application do
    [
      extra_applications: [:crypto, :logger],
      mod: {Vxpipe.CallEngine.Application, []},
      env: [process_names: [adapter: Vxpipe.CallEngine.ProcessNames.RegistryAdapter]]
    ]
  end

  # Run "mix help deps" to learn about dependencies.
  defp deps do
    [
      {:bandit, "~> 1.15", only: :test},
      {:decimal, "~> 3.1 and >= 3.1.2", override: true},
      {:jsv, "~> 0.26 and >= 0.26.2"},
      # Skip the Lynx Lake alias for plain tests. bin/verify-lynx builds the prover.
      {:lynx, "~> 0.2.0",
       only: :test,
       compile:
         "MIX_ENV=test mix do compile.erlang + compile.elixir + compile.app && ln -sfn _build/test/lib/lynx/ebin ebin"},
      {:membrane_audio_mix_plugin, "~> 0.16.5"},
      {:membrane_core, "~> 1.0"},
      {:membrane_raw_audio_format, "~> 0.12.3"},
      {:mint, "~> 1.10 and >= 1.10.2"},
      {:mint_web_socket, "~> 1.0.6"},
      {:msgpax, "~> 2.4"},
      {:nx, "== 0.11.0"},
      # Switch back to upstream after elixir-nx/ortex#58 lands.
      {:ortex, github: "HashNuke/ortex", branch: "feat/onnx-intra-op-threads"},
      {:req, "~> 0.7.4"},
      {:req_llm, "1.31.0"},
      {:solid, "~> 1.5.1"},
      {:telemetry, "~> 1.3"},
      {:tz, "~> 0.28"},
      {:vxpipe_agent_runtime, in_umbrella: true},
      {:vxpipe_mcp, in_umbrella: true},
      {:vxpipe_providers, in_umbrella: true}
    ]
  end
end
