defmodule Vxpipe.CallEngine.Speech.ConversationLanguages do
  @moduledoc "Validates call-wide language preferences and pins supported hints into the resolved speech selections."

  alias Vxpipe.CallEngine.CallSpec.CapabilitySelection
  alias Vxpipe.CallEngine.ResolvedCallPlan
  alias Vxpipe.CallEngine.Speech.ModelLanguages
  alias Vxpipe.CallEngine.Speech.RimeSpeakerLanguages

  @external_resource Path.expand("../../../../priv/conversation_languages.json", __DIR__)
  @tags @external_resource |> File.read!() |> JSON.decode!()
  @allowed MapSet.new(@tags)
  @speech_kinds %{
    speech_to_text: :stt,
    output_speech_to_text: :stt,
    speech_to_speech: :sts,
    text_to_speech: :tts
  }

  def supported_tags, do: @tags

  def validate(values) when is_list(values) and length(values) <= length(@tags) do
    if Enum.all?(values, &MapSet.member?(@allowed, &1)) and Enum.uniq(values) == values,
      do: {:ok, values},
      else: :error
  end

  def validate(_), do: :error

  def pin(plan, nil), do: plan

  def pin(%ResolvedCallPlan{} = plan, preferences) do
    participants =
      Map.new(plan.participants, fn {key, participant} ->
        capabilities =
          Enum.reduce(@speech_kinds, participant.capabilities, fn {field, kind}, acc ->
            Map.update!(acc, field, &pin_selection(&1, kind, preferences))
          end)

        {key, %{participant | capabilities: capabilities}}
      end)

    opening =
      case plan.opening_audio do
        nil -> nil
        audio -> %{audio | text_to_speech: pin_selection(audio.text_to_speech, :tts, preferences)}
      end

    %{plan | participants: participants, opening_audio: opening}
  end

  defp pin_selection(nil, _, _), do: nil

  defp pin_selection(%CapabilitySelection{} = selection, kind, preferences) do
    model =
      if {kind, selection.provider, selection.model} == {:stt, "deepgram", "flux"},
        do: "flux-general-multi",
        else: selection.model

    options =
      if kind == :stt and selection.provider == "elevenlabs",
        do: Map.delete(selection.options, "language_code"),
        else: selection.options

    languages =
      case {kind, selection.provider, model} do
        {:tts, "rime", "coda"} ->
          RimeSpeakerLanguages.hint(preferences, Map.get(options, "speaker"))

        _ ->
          resolve(preferences, kind, selection.provider, model)
      end

    selection
    |> Map.put(:languages, languages)
    |> Map.put(:model, model)
    |> Map.put(:options, options)
  end

  def resolve(preferences, kind, "sarvam", model)
      when {kind, model} in [{:stt, "saaras:v4"}, {:tts, "bulbul:v4-flash"}] do
    %{values: locales} = ModelLanguages.descriptor(kind, "sarvam", model)
    fallback = if kind == :tts, do: ["en-IN"], else: []

    Enum.find_value(preferences || [], fallback, fn tag ->
      Enum.find_value(locales, fn locale ->
        if tag == locale or tag <> "-IN" == locale, do: [locale]
      end)
    end)
  end

  def resolve(preferences, kind, "soniox", model)
      when {kind, model} in [{:stt, "stt-rt-v6"}, {:tts, "tts-rt-v2"}] do
    %{values: values, multiple: multiple} = ModelLanguages.descriptor(kind, "soniox", model)
    preferences = Enum.map(preferences || [], &soniox_language(&1, kind))

    case resolve_supported(preferences, values, multiple) do
      [] when kind == :tts -> ["en"]
      codes -> codes
    end
  end

  def resolve(preferences, _, _, _) when preferences in [nil, []], do: []
  def resolve(_, :stt, "deepgram", "flux-general-en"), do: []
  def resolve(_, :tts, "deepgram", "flux"), do: []
  # Coda voices each serve one language; hints follow the selected speaker
  # (default astra/English) instead of assuming English for every voice.
  def resolve(preferences, :tts, "rime", "coda"),
    do: RimeSpeakerLanguages.hint(preferences, nil)

  def resolve(preferences, :stt, "inworld", "inworld/inworld-stt-1" = model) do
    %{values: values} = ModelLanguages.descriptor(:stt, "inworld", model)
    resolve_supported(Enum.map(preferences, &mandarin_base/1), values, false)
  end

  def resolve(preferences, :stt, provider, model)
      when {provider, model} in [
             {"elevenlabs", "scribe_v2_realtime"},
             {"elevenlabs", "scribe_v3_live"},
             {"assemblyai", "assemblyai-stt-3-7-realtime-agent"}
           ] do
    %{values: values} = ModelLanguages.descriptor(:stt, provider, model)

    preferences
    |> Enum.map(&mandarin_base/1)
    |> resolve_supported(values, true)
  end

  def resolve(preferences, :tts, "fish_audio", "s2.1-pro") do
    %{values: values} = ModelLanguages.descriptor(:tts, "fish_audio", "s2.1-pro")

    preferences
    |> Enum.map(fn
      "cmn" -> "zh"
      "cmn-" <> region -> "zh-" <> region
      tag -> tag
    end)
    |> Enum.filter(&(&1 in values))
    |> Enum.take(1)
  end

  def resolve(preferences, kind, provider, model) do
    case ModelLanguages.descriptor(kind, provider, model) do
      nil ->
        []

      %{values: values, multiple: multiple} = descriptor ->
        preferences
        |> resolve_supported(values, multiple)
        |> ModelLanguages.limit_hints(descriptor)
    end
  end

  def resolve_supported(preferences, values, multiple) do
    lookup = Map.new(values, fn code -> {String.downcase(code), code} end)

    codes =
      preferences
      |> Enum.map(fn tag ->
        key = String.downcase(tag)
        lookup[key] || lookup[key |> String.split("-", parts: 2) |> hd()]
      end)
      |> Enum.reject(&is_nil/1)
      |> Enum.uniq()

    if multiple, do: codes, else: Enum.take(codes, 1)
  end

  defp soniox_language(tag, kind) do
    [base | subtags] = String.split(String.downcase(tag), "-")
    base = if base == "cmn", do: "zh", else: base
    scripts = Enum.filter(subtags, &(byte_size(&1) == 4))

    case {kind, base} do
      {:tts, "zh"} ->
        if Enum.any?(subtags, &(&1 in ["tw", "hk", "mo", "hant"])) or scripts -- ["hans"] != [],
          do: "",
          else: base

      {:tts, code} when code in ["sr", "bs"] ->
        if scripts -- ["latn"] == [], do: base, else: ""

      {:tts, "kk"} ->
        if scripts -- ["cyrl"] == [], do: base, else: ""

      _ ->
        base
    end
  end

  # These recognizers use zh for Mandarin and a separate yue code for Cantonese.
  defp mandarin_base("cmn"), do: "zh"
  defp mandarin_base("cmn-" <> _), do: "zh"
  defp mandarin_base(tag), do: tag
end
