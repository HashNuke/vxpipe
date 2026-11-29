defmodule Vxpipe.Providers.FishAudio.ProtocolTest do
  use ExUnit.Case, async: true
  alias Vxpipe.Providers.FishAudio.Protocol

  test "audio is a MessagePack bin even when its bytes are valid UTF-8" do
    assert {:binary, bytes} = Protocol.audio("hi")
    assert :binary.match(bytes, <<0xC4, 2, "hi">>) != :nomatch
    assert :binary.match(bytes, <<0xA5, "audio">>) != :nomatch
  end

  test "accepts one bounded binary map and rejects malformed frames" do
    assert {:ok, %{"type" => "session_done"}} =
             Protocol.decode(Protocol.frame(%{type: "session_done"}))

    for frame <- [
          {:text, "{}"},
          {:binary, <<0xC1>>},
          {:binary, <<0x80, 0x80>>},
          {:binary, :binary.copy(<<0>>, 1_048_577)}
        ] do
      assert {:error, :invalid_message} = Protocol.decode(frame)
    end
  end
end
