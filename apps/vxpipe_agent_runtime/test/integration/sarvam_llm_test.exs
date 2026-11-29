defmodule Vxpipe.AgentRuntime.Integration.SarvamLLMTest do
  use ExUnit.Case, async: false
  @moduletag :live_providers
  @moduletag :live_sarvam
  @moduletag timeout: 90_000
  @moduletag capture_log: true

  test "streamed tool call, continuation and reported usage" do
    # Only the status and a boolean entitlement check enter assertion output.
    key = System.fetch_env!("SARVAM_API_KEY")

    {:ok, response} =
      Req.get("https://api.sarvam.ai/v2/models",
        headers: [{"authorization", "Bearer " <> key}],
        receive_timeout: 10_000,
        retry: false,
        redirect: false
      )

    assert response.status == 200

    entitled =
      Enum.any?(response.body["data"], &(&1["id"] == "sarvam-105b"))

    assert entitled, "workspace does not list the pinned tool-capable model"
    assert :ok = Vxpipe.AgentRuntime.LiveLLMContract.run("sarvam")
  end
end
