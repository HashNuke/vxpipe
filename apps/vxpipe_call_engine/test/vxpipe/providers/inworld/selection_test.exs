defmodule Vxpipe.Providers.Inworld.SelectionTest do
  use ExUnit.Case, async: true

  alias Vxpipe.CallEngine.{CapabilityCatalog, ModelCatalog, SpeechRuntimeOptions}
  alias Vxpipe.CallEngine.CallSpec.CapabilitySelection

  test "saved Inworld chat selections tell the operator to choose another provider" do
    assert {:error, error} =
             CapabilitySelection.new(
               %{provider: "inworld", model: "openai/gpt-5"},
               :model_inference,
               ["model_inference"]
             )

    assert error.details["reason"] ==
             "Inworld supports speech only. Choose another model provider."
  end

  test "the saved caller VAD setting assigns manual turn control to the room" do
    input = %{provider: "inworld", model: "inworld/inworld-stt-1", vad: true}
    assert {:ok, selection} = CapabilitySelection.new(input, :speech_to_text, [])
    assert {:ok, opts} = CapabilityCatalog.speech_options(selection)
    assert opts[:turn_detection] == :manual
  end

  test "saved selections resolve to installed adapters with public speech settings" do
    for {kind, model, languages, adapter} <- [
          {:speech_to_text, "inworld/inworld-stt-1", ["fil"],
           Vxpipe.Providers.Inworld.STTSession},
          {:output_speech_to_text, "inworld/inworld-stt-1", ["zh"],
           Vxpipe.Providers.Inworld.STTSession},
          {:text_to_speech, "inworld-tts-2", ["es-MX"], Vxpipe.Providers.Inworld.TTSSession}
        ] do
      assert {:ok, [%{id: ^model}]} = ModelCatalog.models("inworld", Atom.to_string(kind))
      input = %{provider: "inworld", model: model, credential_name: "studio"}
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
