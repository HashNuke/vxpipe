defmodule Vxpipe.Console.RecordingPlaybackTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  @moduletag :laws

  alias Vxpipe.Console.RecordingOffsets

  # Inputs describe a completed native turn on a 16 kHz track.
  laws "native seeks stay inside the completed turn and three frames" do
    law(boundary(), expects: RecordingOffsets.seekable?(100, 1060, 1061, 16000))
    law(late(), expects: not RecordingOffsets.seekable?(100, 1061, 1200, 16000))
    law(ended(), expects: not RecordingOffsets.seekable?(100, 1060, 1060, 16000))
  end

  # Inputs represent matching speech evidence, track coverage and an archived gap.
  def seekable?(spoken, covered, gap), do: spoken and covered and not gap

  laws "only recorded speech offers a playback jump" do
    law(recorded(), expects: seekable?(true, true, false))
    law(typed(), expects: not seekable?(false, true, false))
    law(missing(), expects: not seekable?(true, false, false))
    law(denied(), expects: not seekable?(true, true, true))
  end

  # The presenter resolves output identity, timestamps and connection history.
  # These inputs describe a start before the first retained speaker sample.
  def first_frame?(original, within_frame, same_output, spans_start, gap) do
    original and within_frame and same_output and spans_start and not gap
  end

  laws "an early delivery can seek only to its own recorded first frame" do
    law(greeting(), expects: first_frame?(true, true, true, true, false))
    law(reconnected(), expects: not first_frame?(false, true, true, true, false))
    law(too_early(), expects: not first_frame?(true, false, true, true, false))
    law(other_output(), expects: not first_frame?(true, true, false, true, false))
    law(ended_early(), expects: not first_frame?(true, true, true, false, false))
    law(unrecorded(), expects: not first_frame?(true, true, true, true, true))
  end

  # Resolve the prior sentence, its final recorded sample and the next
  # covered frame from the ordered delivery events and the track manifest.
  def continuation?(matched_pair, same_scope, previous_recorded, target) do
    matched_pair and same_scope and previous_recorded and target
  end

  laws "a pause can end at the next recorded sentence in the same turn" do
    law(continued(), expects: continuation?(true, true, true, true))
    law(no_start(), expects: not continuation?(false, true, true, true))
    law(changed_policy(), expects: not continuation?(true, false, true, true))
    law(absent_prior(), expects: not continuation?(true, true, false, true))
    law(inside_gap(), expects: not continuation?(true, true, true, false))
  end
end
