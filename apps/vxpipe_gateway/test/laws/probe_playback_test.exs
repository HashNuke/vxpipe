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

  def next_interval(late, _debt, _depth) when late >= 5, do: 15
  def next_interval(late, _debt, depth) when depth < 3, do: 20 - late
  def next_interval(late, debt, _depth) when debt >= 5 - late, do: 15
  def next_interval(late, debt, _depth), do: 20 - late - debt

  laws "adaptive catch-up spaces listener frames by at least fifteen milliseconds" do
    law(stalled(), expects: next_interval(63, 0, 3) >= 15)
    law(retiring(), expects: next_interval(2, 60, 3) == 15)
    law(fraction(), expects: next_interval(2, 1, 3) == 17)
    law(shallow(), expects: next_interval(2, 60, 2) == 18)
    law(dry(), expects: next_interval(0, 60, 0) == 20)
    law(steady(), expects: next_interval(0, 0, 3) == 20)
  end

  def full_window?(retained, observed, breaks), do: retained == observed and breaks == 0

  laws "a contiguous excerpt alone never certifies a broken window" do
    law(intact(), expects: full_window?(50, 50, 0))
    law(broken(), expects: not full_window?(47, 47, 1))
    law(short(), expects: not full_window?(32, 47, 0))
  end

  def hold?(adaptive, restart, depth, late), do: adaptive and restart and depth == 1 and late < 20

  laws "only a thin timely restart can add a single tick" do
    law(thin(), expects: hold?(true, true, 1, 0))
    law(playing(), expects: not hold?(true, false, 1, 0))
    law(full(), expects: not hold?(true, true, 2, 0))
    law(late(), expects: not hold?(true, true, 1, 20))
    law(fixed(), expects: not hold?(false, true, 1, 0))
  end

  # Distance from the previous high sequence, reduced modulo 2^16.
  def fresh?(distance), do: distance > 0 and distance < 32_768

  laws "refilling a paused listener cannot admit a pre-pause packet" do
    law(delayed(), expects: not fresh?(65_535))
    law(duplicate(), expects: not fresh?(0))
    law(wrapped(), expects: fresh?(1))
    law(reordered(), expects: fresh?(2))
  end
end
