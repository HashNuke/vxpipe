defmodule Vxpipe.CallEngine.Integration.FishAudioVoicesTest do
  use ExUnit.Case, async: false
  @moduletag :live_providers
  @moduletag :live_fish_audio
  alias Vxpipe.CallEngine.VoiceCatalog
  alias Vxpipe.Providers.LiveModels

  test "the candidate public voice is accessible and workspace enumeration is authorized" do
    scope = %{
      provider: "fish_audio",
      capability: "text_to_speech",
      model: LiveModels.speech("fish_audio", :tts)
    }

    payload = %{"api_key" => System.fetch_env!("FISHAUDIO_API_KEY")}
    id = LiveModels.speech("fish_audio", :tts_voice)
    assert {:ok, %{id: ^id}} = VoiceCatalog.get(scope, id, payload)

    for filters <- [%{}, %{"self" => true}] do
      assert {:ok, %{voices: entries}} =
               VoiceCatalog.list(scope, %{"filters" => filters}, payload)

      assert is_list(entries)
    end
  end
end
