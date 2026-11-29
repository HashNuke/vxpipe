defmodule Vxpipe.AgentRuntime.Integration.InworldLLMTest do
  use ExUnit.Case, async: false
  @moduletag :live_providers
  @moduletag :live_inworld
  @moduletag timeout: 90_000
  @moduletag capture_log: true

  test "streamed tool call, continuation and reported usage" do
    # Only the status and a boolean entitlement check enter assertion output.
    key = System.fetch_env!("INWORLD_API_KEY")

    {:ok, response} =
      Req.get("https://api.inworld.ai/llm/v1alpha/models",
        headers: [{"authorization", "Basic " <> key}],
        params: [provider: "openai", model: "gpt-5"],
        retry: false,
        redirect: false
      )

    assert response.status == 200

    entitled =
      Enum.any?(response.body["models"], fn model ->
        model["id"] == "openai/gpt-5" and
          get_in(model, ["spec", "capabilities", "functionCalling"]) == true
      end)

    assert entitled, "workspace does not list the pinned tool-capable model"
    assert :ok = Vxpipe.AgentRuntime.LiveLLMContract.run("inworld")
  end
end
