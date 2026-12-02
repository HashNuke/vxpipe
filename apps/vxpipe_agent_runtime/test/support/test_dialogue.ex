defmodule Vxpipe.AgentRuntime.TestDialogue do
  @moduledoc false

  def speaker(text) do
    JSON.encode!(%{
      type: "participant_message",
      participant_id: "agent",
      agent_mode: "speaker",
      message: text
    })
  end
end
