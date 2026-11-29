defmodule Vxpipe.CallEngine.Speech.SarvamLanguagesTest do
  use ExUnit.Case, async: true
  alias Vxpipe.CallEngine.Speech.ConversationLanguages

  test "selects the first supported locale, including bare Indian languages" do
    for {kind, model, fallback} <- [{:stt, "saaras:v4", []}, {:tts, "bulbul:v4-flash", ["en-IN"]}] do
      resolve = &ConversationLanguages.resolve(&1, kind, "sarvam", model)
      assert resolve.(["hi"]) == ["hi-IN"]
      assert resolve.(["en-US", "or"]) == ["or-IN"]
      assert resolve.(["en-IN", "hi"]) == ["en-IN"]

      for prefs <- [[], ["en-US"], ["ur-PK"], ["pa-Guru-IN", "sd-Arab-IN"]] do
        assert resolve.(prefs) == fallback
      end
    end
  end
end
