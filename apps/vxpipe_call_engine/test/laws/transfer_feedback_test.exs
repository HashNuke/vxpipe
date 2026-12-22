defmodule Vxpipe.CallEngine.TransferFeedbackTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  @moduletag :laws
  alias Vxpipe.CallEngine.Capability.SpeechToSpeech.ToolEvents
  alias Vxpipe.CallEngine.RoomAuthority.SpeechToSpeech.Tools

  alias Vxpipe.CallEngine.RoomAuthority.AgentOutput

  alias Vxpipe.CallEngine.Tool.InvocationRecord

  laws "only a committed handoff silences the transferring desk" do
    law(committed(),
      expects: InvocationRecord.transfer_reply_mode(:participant_transfer_committed) == :retain
    )

    law(failed(),
      expects: InvocationRecord.transfer_reply_mode(:transfer_unavailable) == :standard
    )
  end

  # Recovery clears media for the old output, not unrelated work.
  laws "only the interrupted caller's outstanding speech needs settlement" do
    law(cut(), expects: AgentOutput.cleared_speech?("caller", "caller", 1))
    law(quiet(), expects: not AgentOutput.cleared_speech?("caller", "caller", 0))
    law(other(), expects: not AgentOutput.cleared_speech?("other", "caller", 1))
  end

  # A keypad refusal authorizes only an explanation until a fresh caller onset.
  laws "a transfer explanation cannot trigger a tool" do
    law(keep_retry(), expects: ToolEvents.reply_notice(true, "notice") == "notice")
    law(second_failure(), expects: ToolEvents.restrict_reply?(true, false))

    law(refused(),
      expects:
        Tools.authorize_reply(nil, ToolEvents.reply_notice(true, nil)) == {:error, :unauthorized}
    )

    law(resumed(),
      expects: Tools.authorize_reply(nil, ToolEvents.reply_notice(false, nil)) == :ok
    )

    law(retry(),
      expects:
        Tools.authorize_reply(nil, ToolEvents.reply_notice(false, "notice")) ==
          {:error, :unauthorized}
    )
  end
end
