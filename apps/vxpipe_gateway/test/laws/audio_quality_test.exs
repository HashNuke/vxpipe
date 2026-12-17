defmodule Vxpipe.Gateway.AudioQualityLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case

  alias Vxpipe.Gateway.AudioQuality.{Playout, Reception}

  @moduletag :laws

  # Inputs are integer counts from one epoch. ExUnit covers parsing,
  # reordering, process scheduling and observer admission.
  laws "direct playout recovery" do
    law(no_initial_gap(now), expects: Playout.missing_ms(nil, now, false) == 0)
    law(no_tail_gap(), expects: Playout.missing_ms(20, 200, true) == 0)
    law(no_partial_frame(), expects: Playout.missing_ms(20, 39, false) == 0)
    law(three_frames(), expects: Playout.missing_ms(20, 80, false) == 60)
  end

  laws "receiver measurement availability" do
    law(no_denominator(), expects: not Reception.valid_counts?(0, 0))
    law(duplicate_excess(), expects: not Reception.valid_counts?(10, 11))
    law(inconsistent_remote_loss(), expects: not Reception.valid_counts?(10, -1))
    law(complete_loss(), expects: Reception.valid_counts?(10, 0))
    law(no_missing_packets(), expects: Reception.valid_counts?(10, 10))
  end
end
