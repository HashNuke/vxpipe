defmodule Vxpipe.Providers.Sarvam.SelectionTest do
  use ExUnit.Case, async: true

  alias Vxpipe.CallEngine.{CapabilityCatalog, ModelCatalog, SpeechRuntimeOptions}
  alias Vxpipe.CallEngine.CallSpec.CapabilitySelection

  test "the saved caller VAD setting assigns manual turn control to the room" do
    input = %{provider: "sarvam", model: "saaras:v4", vad: true}
    assert {:ok, selection} = CapabilitySelection.new(input, :speech_to_text, [])
    assert {:ok, opts} = CapabilityCatalog.speech_options(selection)
    assert opts[:turn_detection] == :manual
  end

  test "saved selections resolve to installed adapters with public speech settings" do
    for {kind, model, languages, adapter} <- [
          {:speech_to_text, "saaras:v4", ["hi-IN"], Vxpipe.Providers.Sarvam.STTSession},
          {:output_speech_to_text, "saaras:v4", ["or-IN"], Vxpipe.Providers.Sarvam.STTSession},
          {:text_to_speech, "bulbul:v4-flash", ["en-IN"], Vxpipe.Providers.Sarvam.TTSSession},
          {:model_inference, "sarvam-105b", [], Vxpipe.AgentRuntime.Provider.ReqLLM}
        ] do
      assert {:ok, [%{id: ^model}]} = ModelCatalog.models("sarvam", Atom.to_string(kind))
      input = %{provider: "sarvam", model: model, credential_name: "studio"}
      input = if languages == [], do: input, else: Map.put(input, :languages, languages)
      assert {:ok, selection} = CapabilitySelection.new(input, kind, [])
      assert :ok = CapabilityCatalog.validate(selection)
      assert {:ok, ^adapter} = CapabilityCatalog.adapter(selection)
      assert CapabilityCatalog.credential_required?(selection)

      if languages != [] do
        assert {:ok, opts} = CapabilityCatalog.speech_options(selection)
        assert opts[:language] == hd(languages)
        assert {:ok, _} = SpeechRuntimeOptions.resolve(nil, adapter, kind)
      end
    end
  end
end
