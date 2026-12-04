defmodule Vxpipe.CallEngine.CallSpec.CapabilityRequirements do
  @moduledoc "Effective capability selections and their source paths, including transfer destinations."

  alias Vxpipe.CallEngine.{CallSpec, CapabilityCatalog}
  alias Vxpipe.CallEngine.CallSpec.{Capabilities, Guardrails, OpeningAudio}

  def all(%CallSpec{} = call_spec) do
    participants =
      call_spec.participants
      |> Enum.sort_by(fn {ref, _participant} -> ref end)
      |> Enum.flat_map(fn {_ref, participant} ->
        effective(participant, call_spec.default_capabilities)
      end)

    opening =
      OpeningAudio.voice_requirement(call_spec.opening_audio, call_spec.default_capabilities)

    decisions = decisions_requirement(call_spec)

    Enum.reject(participants ++ [opening, decisions], fn {selection, _path} ->
      is_nil(selection)
    end)
  end

  def credentials(%CallSpec{} = call_spec) do
    call_spec
    |> all()
    |> Enum.filter(fn {selection, _path} -> CapabilityCatalog.credential_required?(selection) end)
    |> Enum.uniq_by(fn {selection, _path} -> {selection.provider, selection.credential_name} end)
  end

  def effective(participant, defaults) do
    kinds =
      if participant.kind == :human,
        do: [:speech_to_text],
        else: [:speech_to_speech, :model_inference, :text_to_speech, :output_speech_to_text]

    Enum.map(kinds, &effective_ref(participant, defaults, &1))
  end

  def effective_ref(participant, defaults, kind) do
    case Capabilities.ref(participant.capabilities, kind) do
      nil ->
        inherited =
          unless kind in CallSpec.Participant.excluded_model_kinds(participant.model_type),
            do: Capabilities.ref(defaults, kind)

        {inherited, ["defaults", "capabilities", Atom.to_string(kind)]}

      selection ->
        {selection,
         ["participants", participant.call_spec_key, "capabilities", Atom.to_string(kind)]}
    end
  end

  defp decisions_requirement(%CallSpec{} = call_spec) do
    selection =
      if Guardrails.required?(call_spec.participants),
        do: call_spec.default_capabilities.decisions

    {selection, ["defaults", "capabilities", "decisions"]}
  end
end
