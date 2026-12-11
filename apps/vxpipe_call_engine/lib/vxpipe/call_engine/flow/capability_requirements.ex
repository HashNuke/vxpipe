defmodule Vxpipe.CallEngine.Flow.CapabilityRequirements do
  @moduledoc "Resolves model consumers to selections and their editable source paths."

  alias Vxpipe.CallEngine.{CapabilityCatalog, Flow}
  alias Vxpipe.CallEngine.Flow.{Capabilities, Guardrails, OpeningAudio}

  def consumers(%Flow{} = flow) do
    uses =
      flow.participants
      |> Enum.sort_by(&elem(&1, 0))
      |> Enum.flat_map(fn {_key, participant} ->
        owned = runtimes(participant, flow)
        owned ++ shared_uses(participant, owned, flow) ++ guardrail_use(participant, flow)
      end)

    opening =
      if match?(%OpeningAudio{type: :text}, flow.opening_audio) do
        {voice, path} =
          OpeningAudio.voice_requirement(flow.opening_audio, flow.default_capabilities)

        [use_for("__entry__", :opening, :text_to_speech, :required, voice, path)]
      else
        []
      end

    uses ++ opening
  end

  def model_type(agent, flow), do: agent.model_type || flow.default_model_type

  def response_kinds(:llm), do: [:model_inference, :text_to_speech]
  def response_kinds(:speech_to_speech), do: [:speech_to_speech]

  @doc "Voice capabilities for an effective response path, shared with voice summaries."
  @spec voice_kinds(:llm | :speech_to_speech | term()) :: [:text_to_speech | :speech_to_speech]
  def voice_kinds(:llm), do: response_kinds(:llm) -- [:model_inference]
  def voice_kinds(:speech_to_speech), do: response_kinds(:speech_to_speech)
  def voice_kinds(_other), do: [:text_to_speech, :speech_to_speech]

  @doc """
  Effective voice kinds for an agent and call default model type.

  Accepts the atom types used by compiled flows and the string types used by
  stored flow sources. A missing effective type preserves both voice kinds so
  legacy sources without `defaults.model_type` keep their previous summaries.
  """
  @spec effective_voice_kinds(term(), term()) :: [:text_to_speech | :speech_to_speech]
  def effective_voice_kinds(agent_type, default_type) do
    case normalize_model_type(agent_type) || normalize_model_type(default_type) do
      nil -> voice_kinds(nil)
      effective -> voice_kinds(effective)
    end
  end

  defp normalize_model_type(:llm), do: :llm
  defp normalize_model_type(:speech_to_speech), do: :speech_to_speech
  defp normalize_model_type("llm"), do: :llm
  defp normalize_model_type("speech_to_speech"), do: :speech_to_speech
  defp normalize_model_type(_other), do: nil

  def planned_model_type(%{model_type: type}) when type in [:llm, :speech_to_speech], do: type
  def planned_model_type(%{capabilities: %{speech_to_speech: nil}}), do: :llm
  def planned_model_type(_native), do: :speech_to_speech

  def responses(agent, flow) do
    agent
    |> model_type(flow)
    |> response_kinds()
    |> Enum.map(&resolve(agent, flow, &1, :agent_reply, :required))
  end

  def runtimes(%{kind: :agent} = agent, flow) do
    response = responses(agent, flow)

    if model_type(agent, flow) == :speech_to_speech do
      output = resolve(agent, flow, :output_speech_to_text, :output_recognition, :optional)
      response ++ [output]
    else
      response
    end
  end

  def runtimes(%{kind: :human} = human, flow) do
    if human.flow_key == flow.entry_caller do
      required? =
        Enum.any?(flow.participants, fn {_key, participant} ->
          needs_caller_stt?(participant, flow)
        end)

      [
        resolve(
          human,
          flow,
          :speech_to_text,
          :caller_recognition,
          if(required?, do: :required, else: :optional)
        )
      ]
    else
      [resolve(human, flow, :speech_to_text, :staff_transcription, :optional)]
    end
  end

  def runtimes(%{kind: :entry} = entry, flow) do
    {voice, path} = entry_briefing(flow)

    if voice,
      do: [use_for(entry.flow_key, :staff_briefing, :text_to_speech, :optional, voice, path)],
      else: []
  end

  defp needs_caller_stt?(%{kind: :agent} = agent, flow) do
    case responses(agent, flow) do
      [%{kind: :speech_to_speech, selection: selection}] ->
        not is_nil(selection) and
          Map.get(selection.options, "turn_control") in ["external", "hybrid"]

      _text_path ->
        true
    end
  end

  defp needs_caller_stt?(_participant, _flow), do: false

  defp shared_uses(%{kind: :agent} = agent, owned, flow) do
    for use <- owned, purpose <- shared_purposes(agent, use.kind, flow) do
      %{use | purpose: purpose, status: :shared}
    end
  end

  defp shared_uses(_participant, _owned, _flow), do: []

  defp shared_purposes(agent, kind, flow) do
    first_message? =
      agent.first_message == :generated or
        (agent.first_message == :fixed and kind != :model_inference)

    for {purpose, true} <- [
          {:first_message, first_message? and kind != :output_speech_to_text},
          {:caller_idle, kind in [:model_inference, :text_to_speech]},
          {:action_announcement, kind == :text_to_speech},
          {:transfer_recovery, kind == :text_to_speech and agent.transfers != []},
          {:native_caller_evidence,
           kind == :speech_to_speech and is_nil(flow.default_capabilities.speech_to_text) and
             not needs_caller_stt?(agent, flow)}
        ],
        do: purpose
  end

  defp guardrail_use(participant, flow) do
    List.wrap(decisions_use(participant, flow.default_capabilities.decisions))
  end

  def decisions_use(%{kind: :agent} = agent, selection) do
    unless Guardrails.empty?(agent.guardrails) do
      use_for(agent.flow_key, :guardrails, :decisions, :required, selection, [
        "defaults",
        "capabilities",
        "decisions"
      ])
    end
  end

  def decisions_use(_participant, _selection), do: nil

  def unsupported_guardrail_event(%{kind: :agent} = agent, :speech_to_speech) do
    Enum.find([:before_turn, :after_turn], &(Map.fetch!(agent.guardrails, &1) != []))
  end

  def unsupported_guardrail_event(_participant, _type), do: nil

  defp resolve(participant, flow, kind, purpose, status) do
    {selection, path} =
      case Capabilities.ref(participant.capabilities, kind) do
        nil ->
          {Capabilities.ref(flow.default_capabilities, kind),
           ["defaults", "capabilities", Atom.to_string(kind)]}

        ref ->
          {ref, ["participants", participant.flow_key, "capabilities", Atom.to_string(kind)]}
      end

    use_for(participant.flow_key, purpose, kind, status, selection, path)
  end

  defp use_for(owner, purpose, kind, status, selection, path) do
    %{
      owner: owner,
      purpose: purpose,
      kind: kind,
      status: status,
      selection: selection,
      path: path
    }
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

  def missing_models(flow) do
    for %{status: :required, selection: nil, purpose: purpose} = use <- consumers(flow),
        purpose in [:agent_reply, :guardrails] do
      label = if purpose == :guardrails, do: "guardrails", else: "agent replies"

      Vxpipe.CallEngine.Error.new(:missing_model_selection, "A required model is missing.",
        details: %{
          "path" => use.path,
          "consumer" => use.owner,
          "purpose" => Atom.to_string(purpose),
          "reason" => "#{use.owner} requires #{use.kind} for #{label}."
        }
      )
    end
  end

  def credential_groups(flow) do
    flow
    |> consumers()
    |> Enum.filter(&(&1.selection && CapabilityCatalog.credential_required?(&1.selection)))
    |> Enum.group_by(&{&1.selection.provider, &1.selection.credential_name})
    |> Enum.sort_by(&elem(&1, 0))
    |> Enum.map(&elem(&1, 1))
  end

  def credentials(flow) do
    for [first | _] <- credential_groups(flow), do: {first.selection, first.path}
  end
end
