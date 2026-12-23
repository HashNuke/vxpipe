defmodule Vxpipe.Artifacts.UnusedTrackLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  alias Vxpipe.Artifacts.Writer
  @moduletag :laws

  # Manifest completeness includes the absence of gaps and rejected chunks.
  laws "only a cleanly closed empty participant can be unused" do
    law(idle(),
      expects:
        Writer.completion_reason(:empty_recording, :participant_track, :complete, 0, 0) ==
          :unused_track
    )

    law(room(),
      expects:
        Writer.completion_reason(:empty_recording, :room_track, :complete, 0, 0) ==
          :completion_failed
    )

    law(failed(),
      expects:
        Writer.completion_reason(:empty_recording, :participant_track, :incomplete, 0, 0) ==
          :completion_failed
    )

    law(abort_failed(),
      expects:
        Writer.completion_reason(:abort_failed, :participant_track, :complete, 0, 0) ==
          :completion_failed
    )

    law(nonempty(),
      expects:
        Writer.completion_reason(:empty_recording, :participant_track, :complete, 1, 320) ==
          :completion_failed
    )
  end
end
