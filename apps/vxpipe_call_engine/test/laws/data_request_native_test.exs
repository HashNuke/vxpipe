defmodule Vxpipe.CallEngine.DataRequest.NativeLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  alias Vxpipe.CallEngine.Speech.STSInput
  @moduletag :laws

  # The channel verifies the live request reference and, for text inputs, submission. The
  # remaining kind must match its exact operation to authorize agent audio.
  laws "a private platform start is never a caller turn or a greeting" do
    law(tool_reply(), expects: STSInput.start_matches?(:tool_reply_started, :tool_result))

    law(no_tool_input(),
      expects: STSInput.start_matches?(:tool_reply_started, :push_text) == false
    )

    law(no_platform_reply(),
      expects: STSInput.start_matches?(:platform_started, :tool_result) == false
    )

    law(private_response(), expects: STSInput.start_matches?(:platform_started, :platform_event))
    law(opening(), expects: STSInput.start_matches?(:opening_started, :begin_opening))
    law(no_caller(), expects: STSInput.start_matches?(:platform_started, :push_text) == false)

    law(no_opening(),
      expects: STSInput.start_matches?(:platform_started, :begin_opening) == false
    )

    law(no_data(), expects: STSInput.start_matches?(:opening_started, :platform_event) == false)
  end
end
