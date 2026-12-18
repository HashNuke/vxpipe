defmodule Vxpipe.Gateway.MixProject do
  use Mix.Project

  def project do
    [
      app: :vxpipe_gateway,
      version: File.read!(Path.expand("../../VERSION", __DIR__)) |> String.trim(),
      build_path: "../../_build",
      config_path: "../../config/config.exs",
      deps_path: "../../deps",
      lockfile: "../../mix.lock",
      elixir: "~> 1.19",
      aliases: ["compile.g722": &compile_g722/1],
      compilers: [:g722, :unifex, :bundlex] ++ Mix.compilers(),
      elixirc_paths: elixirc_paths(Mix.env()),
      start_permanent: Mix.env() == :prod,
      deps: deps()
    ]
  end

  # Build a standalone executable for the release. Cargo resolves no network dependencies.
  defp compile_g722(_args) do
    target = Path.join(Mix.Project.app_path(), "native")
    dest = Path.join(Mix.Project.app_path(), "priv/sip_g722")
    inputs = Path.wildcard("native/g722/Cargo.*") ++ Path.wildcard("native/g722/src/*.rs")

    if Mix.Utils.stale?(inputs, [dest]) do
      args = [
        "build",
        "--frozen",
        "--release",
        "--manifest-path",
        "native/g722/Cargo.toml",
        "--target-dir",
        target
      ]

      case System.cmd("cargo", args, stderr_to_stdout: true) do
        {_, 0} ->
          File.mkdir_p!(Path.dirname(dest))
          File.cp!(Path.join(target, "release/sip_g722"), dest <> ".new")
          File.rename!(dest <> ".new", dest)
          {:ok, []}

        {error, _} ->
          Mix.raise(error)
      end
    else
      {:noop, []}
    end
  end

  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_env), do: ["lib"]

  # Run "mix help compile.app" to learn about applications.
  def application do
    [
      extra_applications: [:crypto, :logger],
      mod: {Vxpipe.Gateway.Application, []}
    ]
  end

  # Run "mix help deps" to learn about dependencies.
  defp deps do
    [
      {:decimal, "~> 3.1 and >= 3.1.2", override: true},
      {:bandit, "~> 1.15"},
      {:bundlex, "~> 1.2", runtime: false},
      {:cors_plug, "~> 3.0"},
      {:mcp_house, "~> 0.6.0"},
      {:jsv, "~> 0.28.2"},
      # Skip the Lynx Lake alias for plain tests. bin/verify-lynx builds the prover.
      {:lynx, "~> 0.2.0",
       only: :test,
       compile:
         "MIX_ENV=test mix do compile.erlang + compile.elixir + compile.app && ln -sfn _build/test/lib/lynx/ebin ebin"},
      {:sipper, "~> 0.8.0"},
      {:ex_libsrtp, "~> 0.7.4"},
      {:ex_rtp, "~> 0.4.1"},
      {:ex_rtcp, "~> 0.4.2"},
      {:ex_sdp, "~> 1.2"},
      {:ex_sctp, "~> 0.1.3"},
      {:ex_webrtc, "~> 0.17.0"},
      {:membrane_opus_plugin, "~> 0.21.0"},
      {:membrane_precompiled_dependency_provider, "~> 0.2.0", runtime: false},
      {:membrane_raw_audio_parser_plugin, "~> 0.5.0"},
      {:membrane_realtimer_plugin, "~> 0.11.1"},
      {:membrane_rtp_opus_plugin, "~> 0.10.3"},
      {:membrane_rtp_plugin, "~> 0.31.5"},
      {:numbers, "~> 5.2.5", override: true},
      {:plug, "~> 1.20"},
      {:req, "~> 0.7.4"},
      {:telemetry, "~> 1.3"},
      {:unifex, "~> 1.0", runtime: false},
      {:websock, "~> 0.5"},
      {:websock_adapter, "~> 0.6"},
      {:vxpipe_call_engine, in_umbrella: true},
      {:vxpipe_calls, in_umbrella: true},
      {:vxpipe_identity, in_umbrella: true},
      {:vxpipe_providers, in_umbrella: true}
    ]
  end
end
