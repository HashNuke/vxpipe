defmodule Vxpipe.Gateway.Telephony.SIP.G722Test do
  use ExUnit.Case, async: true
  alias Vxpipe.Gateway.Telephony.SIP.G722

  test "only configured SIP routes can advertise a functioning codec" do
    assert G722.capabilities(%{provider: :asterisk}, [:asterisk]) == [:g722, :pcmu]
    assert G722.capabilities(%{provider: :telnyx}, [:asterisk]) == [:pcmu]
    assert G722.capabilities(%{provider: :asterisk}, [:telnyx]) == [:pcmu]
    assert G722.capabilities(%{provider: :telnyx}, [:telnyx]) == [:g722, :pcmu]
    assert G722.capabilities(%{provider: :twilio}, [:twilio]) == [:pcmu]
  end

  test "a continuous 5 kHz tone survives the 64 kb/s wire format with per-leg state" do
    pcm =
      for i <- 0..319,
          into: <<>>,
          do: <<round(9000 * :math.sin(i * 5 * :math.pi() / 8))::signed-little-16>>

    assert {:ok, stream} = G722.open()
    assert {:ok, other} = G722.open()
    assert {:ok, first} = G722.encode(stream, pcm)
    assert byte_size(first) == 160
    assert {:ok, ^first} = G722.encode(other, pcm)
    assert {:ok, <<_::5120>>} = G722.decode(stream, first)

    for _ <- 1..50 do
      assert {:ok, bytes} = G722.encode(stream, pcm)
      refute bytes == first
      assert {:ok, frame} = G722.decode(stream, bytes)
      samples = for <<n::signed-little-16 <- frame>>, do: n
      assert length(samples) == 320
      assert Enum.max(Enum.map(samples, &abs/1)) < 32_767
      assert power(samples, 5000) > power(samples, 3000) * 10
    end
  end

  defp power(samples, hz) do
    for f <- [&:math.sin/1, &:math.cos/1], reduce: 0 do
      sum ->
        v =
          samples
          |> Enum.with_index()
          |> Enum.map(fn {s, i} -> s * f.(i * hz * :math.pi() / 8000) end)
          |> Enum.sum()

        sum + v * v
    end
  end
end
