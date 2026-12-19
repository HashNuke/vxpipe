defmodule Vxpipe.Console.RecordingPlaybackTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  @moduletag :laws

  # Inputs represent matching speech evidence, track coverage and an archived gap.
  def seekable?(spoken, covered, gap), do: spoken and covered and not gap

  laws "only recorded speech offers a playback jump" do
    law(recorded(), expects: seekable?(true, true, false))
    law(typed(), expects: not seekable?(false, true, false))
    law(missing(), expects: not seekable?(true, false, false))
    law(denied(), expects: not seekable?(true, true, true))
  end
end
