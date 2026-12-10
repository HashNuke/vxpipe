defmodule Vxpipe.Gateway.Telephony.CallerRecoveryCueTest do
  use ExUnit.Case, async: true

  alias Vxpipe.CallEngine.OpeningAudio.Asset
  alias Vxpipe.Gateway.Telephony.CallerRecoveryCue

  test "prepares both bundled recordings for a 16 kHz room" do
    for kind <- [:hearing, :repeat] do
      assert {:ok, original} = CallerRecoveryCue.asset(kind)
      assert {:ok, prepared} = CallerRecoveryCue.asset(kind, 16_000)
      assert prepared.sample_rate == 16_000
      assert prepared.duration_ms == original.duration_ms
      assert byte_size(prepared.payload) == 2 * div(byte_size(original.payload) + 5, 6)
      assert {:ok, ^prepared} = CallerRecoveryCue.asset(kind, 16_000)
    end
  end

  test "hearing and repeat cues are distinct playable mono PCM recordings" do
    for kind <- [:hearing, :repeat] do
      assert {:ok, %Asset{sample_rate: 48_000, channels: 1, codec: :linear16} = asset} =
               CallerRecoveryCue.asset(kind)

      assert asset.duration_ms in 500..4_500
      assert div(byte_size(asset.payload), 96) == asset.duration_ms
      refute asset.payload == :binary.copy(<<0>>, byte_size(asset.payload))
    end

    refute CallerRecoveryCue.asset(:hearing) == CallerRecoveryCue.asset(:repeat)
  end
end
