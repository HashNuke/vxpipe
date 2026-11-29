defmodule Vxpipe.Providers.Soniox.LanguagesTest do
  use ExUnit.Case, async: true
  alias Vxpipe.CallEngine.Speech.{ConversationLanguages, ModelLanguages}

  test "each exposed ISO hint can be reached from a curated conversation tag" do
    for {kind, model} <- [stt: "stt-rt-v6", tts: "tts-rt-v2"] do
      %{values: values} = ModelLanguages.descriptor(kind, "soniox", model)

      reached =
        Enum.flat_map(
          ConversationLanguages.supported_tags(),
          &ConversationLanguages.resolve([&1], kind, "soniox", model)
        )

      assert values -- Enum.uniq(reached) == []
    end
  end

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
