defmodule Vxpipe.Console.Integration.ElevenLabsCallProbeTest do
  use ExUnit.Case, async: false

  @tag :live_providers
  @tag :live_elevenlabs
  @tag timeout: 125_000
  test "independent QA peer hears both a greeting and a response" do
    if profile = System.get_env("VXPIPE_PROBE_PROFILE") do
      assert System.get_env("VXPIPE_LIVETESTS_RUNNER") == "1"
      assert File.regular?(profile)
      python = Path.expand("../../../../scripts/diagnostics/call_probe/.venv/bin/python", __DIR__)

      # The caller receives only QA authority. The isolated provider worker
      # obtains its own credential via bin/livetests.
      keep = ~w(HOME PATH XDG_STATE_HOME VXPIPE_QA_API_KEY)
      clear = for key <- Map.keys(System.get_env()), key not in keep, do: {key, nil}

      {_output, status} =
        System.cmd(python, ["-I", "-m", "call_probe.live", profile],
          env: clear,
          stderr_to_stdout: true
        )

      assert status == 0
    else
      flunk("Set VXPIPE_PROBE_PROFILE to a reviewed QA profile before running this case")
    end
  end
end
