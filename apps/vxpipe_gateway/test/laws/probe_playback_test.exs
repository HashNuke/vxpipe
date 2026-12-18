defmodule Vxpipe.Gateway.Laws.ProbePlaybackTest do
  @moduledoc """
  Model the external SIP probe at the Gateway boundary. Sequence distance
  is already reduced modulo 65536. A slot has immediate neighbors only
  if the previous tick played a real frame and the next timestamp is queued.
  These finite models cannot catch drift in Python. The ordered deadline
  model uses integer microseconds for adjacent submissions. Python tests
  exercise real asyncio timer ordering on intentionally inverted arrivals.
  Python tests cover decoding, pitch correlation and the actual event loop.
  """
  use ExUnit.Case, async: true
  use Lynx.Case
  @moduletag :laws

  def recover?(:neighbors, 2, false, :voice), do: true
  def recover?(_, _, _, _), do: false

  laws "the listener cannot extend speech across a missing boundary" do
    law(isolated(), expects: recover?(:neighbors, 2, false, :voice))
    law(talkspurt(), expects: not recover?(:neighbors, 2, true, :voice))
    law(comfort_noise(), expects: not recover?(:neighbors, 2, false, :non_voice))
    law(burst(), expects: not recover?(:missing_previous, 2, false, :voice))
    law(no_future(), expects: not recover?(:missing_next, 2, false, :voice))
    law(timestamp_pause(), expects: not recover?(:neighbors, 1, false, :voice))
  end

  def overlap?(segment, excluded, dropped), do: segment == excluded and dropped == 0

  laws "only the latest intact segment can measure overlap after exclusions" do
    law(current(), expects: overlap?(4, 4, 0))
    law(stale(), expects: not overlap?(3, 4, 0))
    law(dropped(), expects: not overlap?(4, 4, 1))
  end

  def ordered_due(requested, previous) when requested <= previous, do: previous + 1
  def ordered_due(requested, _previous), do: requested

  laws "ordered jitter deadlines have no ties in microseconds" do
    law(overtake(), expects: ordered_due(15_000, 65_000) == 65_001)
    law(equal(), expects: ordered_due(40_000, 40_000) == 40_001)
    law(later(), expects: ordered_due(60_000, 40_000) == 60_000)
  end
end
