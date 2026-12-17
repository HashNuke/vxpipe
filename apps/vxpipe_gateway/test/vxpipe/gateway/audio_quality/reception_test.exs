defmodule Vxpipe.Gateway.AudioQuality.ReceptionTest do
  use ExUnit.Case, async: true

  alias Vxpipe.Gateway.AudioQuality.Reception

  test "counts unique packets across gaps, duplicates, wrap and late recovery" do
    reception = Reception.new(8000)

    assert %{expected: nil, received: nil, missing: nil, jitter_ms: nil} =
             Reception.metrics(reception)

    sample = packets(reception, [65_534, 0, 1, 1])
    assert %{expected: 4, received: 3, missing: 1} = Reception.metrics(sample)
    recovered = packets(sample, [65_535, 65_535])
    assert %{expected: 4, received: 4, missing: 0} = Reception.metrics(recovered)
  end

  test "confirms a restart with two sequential packets and isolates the preceding interval" do
    initial = packets(Reception.new(8000), [18_000, 18_001])
    suspect = packets(initial, [5, 18_002])
    assert %{expected: 3, received: 3} = Reception.metrics(suspect)
    probation = packets(suspect, [7])
    assert {:restart, fresh} = Reception.packet(probation, 8, 1280, 160_000)
    assert %{expected: 2, received: 2, missing: 0} = Reception.metrics(fresh)
  end

  test "normalizes interarrival jitter and preserves the peak across RTP timestamp wrap" do
    for rate <- [8000, 48_000] do
      step = div(rate, 50)
      {:ok, first} = Reception.packet(Reception.new(rate), 1, 4_294_967_296 - step, 0)
      assert Reception.metrics(first).jitter_ms == nil
      {:ok, second} = Reception.packet(first, 2, 0, 36_000)
      {:ok, third} = Reception.packet(second, 3, step, 56_000)
      {:ok, duplicate} = Reception.packet(third, 3, step, 86_000)
      assert %{jitter_ms: 0.9375, peak_jitter_ms: 1.0} = Reception.metrics(duplicate)
    end
  end

  test "remote counts need two reports with advancing sequence and support signed loss corrections" do
    remote = Reception.new(8000)
    {:ok, first} = Reception.report(remote, 65534, 3, 80)
    assert %{expected: nil, missing: nil, jitter_ms: 10.0} = Reception.metrics(first)
    {:ok, second} = Reception.report(first, 65544, 5, 40)

    assert %{expected: 10, received: 8, missing: 2, peak_jitter_ms: 10.0} =
             Reception.metrics(second)

    {:ok, corrected} = Reception.report(second, 65544, 4, 40)
    assert %{expected: 10, received: 9, missing: 1} = Reception.metrics(corrected)
    {:ok, invalid} = Reception.report(corrected, 65547, 16_777_215, 40)
    assert %{expected: nil, received: nil, missing: nil} = Reception.metrics(invalid)
  end

  test "an intervening duplicate cancels restart probation" do
    reception = packets(Reception.new(8000), [1000, 0, 1000, 1, 1001])
    assert %{expected: 2, received: 2, missing: 0} = Reception.metrics(reception)
  end

  test "a reordered remote report cannot create overlapping measurement intervals" do
    reception =
      Enum.reduce([100, 120, 110, 130], Reception.new(8000), fn seq, acc ->
        {:ok, next} = Reception.report(acc, seq, 0, 40)
        next
      end)

    assert %{expected: 30, missing: 0} = Reception.metrics(reception)
    {:ok, suspect} = Reception.report(reception, 1, 0, 80)
    {:restart, fresh} = Reception.report(suspect, 11, 1, 40)
    assert %{expected: 10, missing: 1, peak_jitter_ms: 10.0} = Reception.metrics(fresh)
  end

  defp packets(reception, sequences) do
    Enum.reduce(sequences, reception, fn sequence, acc ->
      {:ok, next} = Reception.packet(acc, sequence, sequence * 160, sequence * 20_000)
      next
    end)
  end
end
