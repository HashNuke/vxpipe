defmodule Vxpipe.CallEngine.TransferFeedbackTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  @moduletag :laws
  alias Vxpipe.CallEngine.Capability.SpeechToSpeech.ToolEvents
  alias Vxpipe.CallEngine.RoomAuthority.SpeechToSpeech.Tools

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
