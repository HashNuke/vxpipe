defmodule Vxpipe.Calls.RecordingCompletionLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  @moduletag :laws

  alias Vxpipe.Calls.CallRecordingStatus

  # Admission and storage availability have already been checked. The last
  # flag is the private closure evidence of capture failing at open or at shutdown.
  laws "recording completeness accounts for failures without an artifact" do
    law(complete(), expects: CallRecordingStatus.completion(true, 4, 0, false) == :complete)
    law(unopened(), expects: CallRecordingStatus.completion(true, 3, 0, true) == :failed)
    law(incomplete(), expects: CallRecordingStatus.completion(true, 4, 1, false) == :failed)
    law(pending(), expects: CallRecordingStatus.completion(false, 0, 0, false) == :pending)
    law(failed(), expects: CallRecordingStatus.completion(false, 0, 0, true) == :failed)
    law(no_audio(), expects: CallRecordingStatus.completion(false, 1, 0, false) == :failed)
  end
end
