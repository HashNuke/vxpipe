defmodule Vxpipe.CallEngine.Speech.InworldLanguagesTest do
  use ExUnit.Case, async: true

  alias Vxpipe.CallEngine.Speech.ConversationLanguages

  test "recognition chooses the first supported base and distinguishes Cantonese from Mandarin" do
    for {tags, expected} <- [
          {["zu", "yue-Hant-HK", "cmn-TW"], ["yue"]},
          {["cmn-TW"], ["zh"]},
          {["zh-TW"], ["zh"]},
          {["fil-PH"], ["fil"]},
          {["hi-IN"], ["hi"]},
          {["en-US"], ["en"]},
          {["zu"], []}
        ] do
      assert ConversationLanguages.resolve(tags, :stt, "inworld", "inworld/inworld-stt-1") ==
               expected
    end

    assert :error = ConversationLanguages.validate(["zh-HK"])
  end

  test "synthesis retains the first compatible evaluated locale" do
    for {tags, expected} <- [
          {["fil-PH", "es-MX", "es-ES"], ["es-MX"]},
          {["es-ES"], ["es-ES"]},
          {["en"], ["en"]},
          {["zu"], []},
          {[], []}
        ] do
      assert ConversationLanguages.resolve(tags, :tts, "inworld", "inworld-tts-2") == expected
    end
  end
end
