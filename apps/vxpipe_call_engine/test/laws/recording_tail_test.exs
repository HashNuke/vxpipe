defmodule Vxpipe.CallEngine.RecordingTailLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  @moduletag :laws

  alias Vxpipe.CallEngine.RoomMixer.RecordingTail

  # Mixer admission supplies complete PCM frames on the room sample clock.
  # Runtime tests cover the recording policy, queue ownership and handoff.
  laws "record only the elapsed samples of an admitted final frame" do
    law(before_room(), expects: RecordingTail.elapsed_samples(998, 1_000, 16_000) == 0)
    law(cutoff(), expects: RecordingTail.elapsed_samples(66_110, 1_000, 16_000) == 1_041_760)
    law(full(), expects: RecordingTail.retained_samples(0, 320, 320) == 320)
    law(partial(), expects: RecordingTail.retained_samples(1_041_600, 1_041_760, 320) == 160)
    law(boundary(), expects: RecordingTail.retained_samples(320, 320, 320) == 0)
    law(future(), expects: RecordingTail.retained_samples(640, 320, 320) == 0)
    law(wideband(), expects: RecordingTail.retained_samples(960, 1_440, 960) == 480)
  end
end
