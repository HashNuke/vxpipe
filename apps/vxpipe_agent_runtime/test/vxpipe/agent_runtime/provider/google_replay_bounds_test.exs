defmodule Vxpipe.AgentRuntime.Provider.GoogleReplayBoundsTest do
  use ExUnit.Case, async: true

  alias ReqLLM.{Context, Response, ToolCall}
  alias Vxpipe.AgentRuntime.Provider.ReqLLM.ResponseNormalizer

  test "valid part coverage accepts small metadata and rejects ambiguous aliases" do
    assert {:ok, _} = normalize(%{thought_signature: "small"})

    assert {:error, :invalid_provider_response} =
             normalize(%{:thought_signature => "small", "thought_signature" => "small"})

    large = String.duplicate("x", 70_000)

    assert {:error, :invalid_provider_response} =
             normalize(%{:thought_signature => large, "thought_signature" => "small"})
  end

  test "part signatures and canonical tool metadata share the private byte bound" do
    small = String.duplicate("x", 10_000)
    assert {:ok, _} = normalize(%{thought_signature: small})
    large = String.duplicate("x", 35_000)
    assert {:error, :invalid_provider_response} = normalize(%{thought_signature: large})
  end

  defp normalize(metadata) do
    {:ok, model} = ReqLLM.model("google:gemini-3.5-flash-lite")
    call = ToolCall.new("call_one", "lookup", "{}") |> ToolCall.put_metadata(metadata)

    response = %Response{
      id: "r",
      model: model.id,
      context: Context.new(),
      message: Context.assistant("", tool_calls: [call]),
      finish_reason: :tool_calls,
      usage: %{}
    }

    ResponseNormalizer.normalize(response, :mode_message_v1, model)
  end
end
