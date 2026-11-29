defmodule Vxpipe.Providers.FishAudioTest do
  use ExUnit.Case, async: true

  alias Vxpipe.Providers.{APIKeyCredential, FishAudio, Registry}

  test "Fish Audio exposes a masked API key binding and two independent speech capabilities" do
    assert {:ok, FishAudio} = Registry.fetch("fish_audio")
    assert FishAudio.id() == "fish_audio"

    assert FishAudio.capabilities() == %{
             credential: APIKeyCredential,
             stt: FishAudio.STTSession,
             tts: FishAudio.TTSSession
           }
  end
end
