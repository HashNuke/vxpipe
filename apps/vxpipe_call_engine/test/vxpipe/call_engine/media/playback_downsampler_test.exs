defmodule Vxpipe.CallEngine.Media.PlaybackDownsamplerTest do
  use ExUnit.Case, async: true
  alias Vxpipe.CallEngine.Media.PlaybackDownsampler

  defp render(chunks) do
    {parts, state} =
      Enum.map_reduce(chunks, PlaybackDownsampler.new(), fn chunk, state ->
        {pcm, timestamp, next} = PlaybackDownsampler.push(state, chunk)
        {{timestamp, pcm}, next}
      end)

    {tail, timestamp} = PlaybackDownsampler.finish(state)

    {output, _} =
      Enum.map_reduce(parts ++ [{timestamp, tail}], 0, fn {at, pcm}, cursor ->
        assert at == cursor
        {pcm, cursor + div(byte_size(pcm), 2)}
      end)

    IO.iodata_to_binary(output)
  end

  defp tone(hz, count) do
    for i <- 0..(count - 1), into: <<>> do
      <<round(12_000 * :math.sin(2 * :math.pi() * hz * i / 24_000))::little-signed-16>>
    end
  end

  test "preserves passband and rejects an out-of-band tone across arbitrary byte chunks" do
    for {hz, minimum, maximum} <- [{2_000, 11_990, 12_010}, {10_000, 0, 5}] do
      input = tone(hz, 4_800)
      expected = render([input])
      assert byte_size(expected) == 6_400
      chunks = for <<chunk::binary-size(15) <- input>>, do: chunk
      assert render(chunks) == expected
      steady = binary_part(expected, 320, 3_200)
      peak = Enum.max(for <<x::little-signed-16 <- steady>>, do: abs(x))
      assert peak in minimum..maximum
    end
  end

  test "drains short utterances to their exact duration and resets by replacing the stream" do
    for samples <- 1..60 do
      pcm = :binary.copy(<<0, 8>>, samples)
      out = render([pcm])
      assert byte_size(out) == 2 * div(2 * samples + 2, 3)
      assert out != :binary.copy(<<0>>, byte_size(out))
    end

    {_, _, _discarded} = PlaybackDownsampler.push(PlaybackDownsampler.new(), tone(1_000, 480))
    assert render([:binary.copy(<<0, 0>>, 480)]) == :binary.copy(<<0, 0>>, 320)
  end
end
