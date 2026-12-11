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

  @doc """
  Response uses for one agent, shared by compiled and raw consumers.

  Takes the participant id, the effective response type and the agent and
  default capabilities, which may each be a `%Capabilities{}` struct, a raw
  capabilities map with string or atom keys, or `nil`. Returns the same
  `{selection, path}` bindings as `response_binding/4` as `:agent_reply` use
  records.
  """
  @spec response_uses(String.t(), :llm | :speech_to_speech, term(), term()) :: [
          %{
            owner: String.t(),
            purpose: :agent_reply,
            kind: atom(),
            status: :required,
            selection: term(),
            path: [String.t()]
          }
        ]
  def response_uses(participant_id, effective_type, agent_caps, default_caps) do
    uses_for_kinds(participant_id, response_kinds(effective_type), agent_caps, default_caps)
  end

  @doc """
  Selects one response binding and its authored path.

  Shared by compiled `Flow`/`Participant` values and raw stored source maps so
  the compiler and voice summaries cannot diverge. `agent_caps` and
  `default_caps` may each be a `%Capabilities{}` struct, a raw capabilities
  map with string or atom keys, or `nil`. `kind` is a known capability atom.
  A `nil` override falls back to the default, mirroring the previous
  `override || default` rule without re-implementing it per consumer.
  """
  @spec response_binding(term(), term(), atom(), String.t()) :: {term(), [String.t()]}
  def response_binding(agent_caps, default_caps, kind, participant_id)
      when kind in [
             :model_inference,
             :text_to_speech,
             :speech_to_speech,
             :speech_to_text,
             :output_speech_to_text,
             :decisions
           ] do
    key = Atom.to_string(kind)
    override = fetch_cap(agent_caps, kind)

    if not is_nil(override) do
      {override, ["participants", participant_id, "capabilities", key]}
    else
      {fetch_cap(default_caps, kind), ["defaults", "capabilities", key]}
    end
  end

  @doc """
  Response voice uses for one agent, shared by compiled and raw consumers.

  Calls `response_uses/4` for the effective type and keeps only the two voice
  kinds. A missing effective type preserves both voice kinds so incomplete
  historical sources keep their previous summaries without full parsing or
  catalog access.
  """
  @spec voice_uses(term(), term(), term(), term(), String.t()) :: [
          %{
            owner: String.t(),
            purpose: :agent_reply,
            kind: atom(),
            status: :required,
            selection: term(),
            path: [String.t()]
          }
        ]
  def voice_uses(agent_type, default_type, agent_caps, default_caps, participant_id) do
    case normalize_model_type(agent_type) || normalize_model_type(default_type) do
      nil ->
        uses_for_kinds(
          participant_id,
          [:text_to_speech, :speech_to_speech],
          agent_caps,
          default_caps
        )

      effective ->
        response_uses(participant_id, effective, agent_caps, default_caps)
        |> Enum.filter(&(&1.kind != :model_inference))
    end
  end

  defp uses_for_kinds(participant_id, kinds, agent_caps, default_caps) do
    for kind <- kinds do
      {selection, path} = response_binding(agent_caps, default_caps, kind, participant_id)

      use_for(participant_id, :agent_reply, kind, :required, selection, path)
    end
  end

  defp fetch_cap(%Capabilities{} = caps, kind), do: Capabilities.ref(caps, kind)

  defp fetch_cap(caps, kind) when is_map(caps) do
    case Map.fetch(caps, Atom.to_string(kind)) do
      {:ok, value} when not is_nil(value) ->
        value

      _otherwise ->
        case Map.fetch(caps, kind) do
          {:ok, value} -> value
          :error -> nil
        end
    end
  end

  defp fetch_cap(_caps, _kind), do: nil

  defp normalize_model_type(:llm), do: :llm
  defp normalize_model_type(:speech_to_speech), do: :speech_to_speech
  defp normalize_model_type("llm"), do: :llm
  defp normalize_model_type("speech_to_speech"), do: :speech_to_speech
  defp normalize_model_type(_other), do: nil

  def planned_model_type(%{model_type: type}) when type in [:llm, :speech_to_speech], do: type
  def planned_model_type(%{capabilities: %{speech_to_speech: nil}}), do: :llm
  def planned_model_type(_native), do: :speech_to_speech

  def responses(agent, flow) do
    response_uses(
      agent.flow_key,
      model_type(agent, flow),
      agent.capabilities,
      flow.default_capabilities
    )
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
          {:transfer_recovery, kind == :text_to_speech and transfers_to_staff?(agent, flow)},
          {:native_caller_evidence,
           kind == :speech_to_speech and is_nil(flow.default_capabilities.speech_to_text) and
             not needs_caller_stt?(agent, flow)}
        ],
        do: purpose
  end

  defp transfers_to_staff?(agent, flow) do
    Enum.any?(agent.transfers, fn key ->
      match?(%{kind: :human, connection: %{admission: :transfer}}, flow.participants[key])
    end)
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
      response_binding(
        participant.capabilities,
        flow.default_capabilities,
        kind,
        participant.flow_key
      )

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
