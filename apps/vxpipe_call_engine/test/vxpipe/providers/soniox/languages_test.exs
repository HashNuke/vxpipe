defmodule Vxpipe.Providers.Soniox.LanguagesTest do
  use ExUnit.Case, async: true
  alias Vxpipe.CallEngine.Speech.{ConversationLanguages, ModelLanguages}

  test "pin Mandarin, deduplicate ordered recognition hints, and honor script-specific synthesis" do
    prefs = ~w(yue-Hant-HK cmn-TW cmn-CN fr-CA en-US fr-FR)
    assert ConversationLanguages.resolve(prefs, :stt, "soniox", "stt-rt-v6") == ~w(zh fr en)
    assert ConversationLanguages.resolve(prefs, :tts, "soniox", "tts-rt-v2") == ["zh"]

    assert ConversationLanguages.resolve(
             ~w(cmn-TW sr-Cyrl bs-Cyrl kk-Latn yue-Hant-HK),
             :tts,
             "soniox",
             "tts-rt-v2"
           ) == ["en"]

    assert ConversationLanguages.resolve([], :stt, "soniox", "stt-rt-v6") == []

    assert %{default: "en", multiple: false} =
             ModelLanguages.descriptor(:tts, "soniox", "tts-rt-v2")
  end
end
