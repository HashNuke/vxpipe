defmodule Vxpipe.Calls.RecordingCompletionLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  @moduletag :laws

  alias Vxpipe.Calls.CallRecordingStatus

  laws "an unused participant cannot mask accepted or rejected audio" do
    law(unused(), expects: CallRecordingStatus.unused_track?(:participant_track, 0, 0, 0))
    law(rejected(), expects: not CallRecordingStatus.unused_track?(:participant_track, 0, 1, 0))
    law(written(), expects: not CallRecordingStatus.unused_track?(:participant_track, 1, 0, 320))
    law(room(), expects: not CallRecordingStatus.unused_track?(:room_track, 0, 0, 0))
  end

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
