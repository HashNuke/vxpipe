defmodule Vxpipe.CallEngine.Flow.CapabilityRequirements do
  @moduledoc "Effective capability selections and their source paths, including transfer destinations."

  alias Vxpipe.CallEngine.{Flow, CapabilityCatalog}
  alias Vxpipe.CallEngine.Flow.{Capabilities, Guardrails, OpeningAudio}

  def all(%Flow{} = flow) do
    participants =
      flow.participants
      |> Enum.sort_by(fn {ref, _participant} -> ref end)
      |> Enum.flat_map(fn {_ref, participant} ->
        effective(participant, flow.default_capabilities)
      end)

    opening =
      OpeningAudio.voice_requirement(flow.opening_audio, flow.default_capabilities)

    decisions = decisions_requirement(flow)

    Enum.reject(participants ++ [opening, entry_briefing(flow), decisions], fn {selection, _path} ->
      is_nil(selection)
    end)
  end

  def entry_briefing(flow) do
    entry = Map.get(flow.participants, "__entry__")

    voice =
      if entry &&
           Enum.any?(entry.keypad_actions, fn action ->
             match?(
               %{kind: :human, connection: %{admission: :transfer}},
               Map.get(flow.participants, action.participant)
             )
           end) do
        flow.default_capabilities.text_to_speech
      end

    {voice, ["defaults", "capabilities", "text_to_speech"]}
  end

  def credentials(%Flow{} = flow) do
    flow
    |> all()
    |> Enum.filter(fn {selection, _path} -> CapabilityCatalog.credential_required?(selection) end)
    |> Enum.uniq_by(fn {selection, _path} -> {selection.provider, selection.credential_name} end)
  end

  def effective(%{kind: :entry}, _defaults), do: []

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
          unless kind in Flow.Participant.excluded_model_kinds(participant.model_type),
            do: Capabilities.ref(defaults, kind)

        {inherited, ["defaults", "capabilities", Atom.to_string(kind)]}

      selection ->
        {selection, ["participants", participant.flow_key, "capabilities", Atom.to_string(kind)]}
    end
  end

  defp decisions_requirement(%Flow{} = flow) do
    selection =
      if Guardrails.required?(flow.participants),
        do: flow.default_capabilities.decisions

    {selection, ["defaults", "capabilities", "decisions"]}
  end
end
