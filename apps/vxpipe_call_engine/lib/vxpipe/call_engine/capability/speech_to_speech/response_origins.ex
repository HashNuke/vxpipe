defmodule Vxpipe.CallEngine.Capability.SpeechToSpeech.ResponseOrigins do
  @moduledoc false

  alias Vxpipe.CallEngine.Capability.SpeechToSpeech.Output
  alias Vxpipe.CallEngine.MediaPolicy.Snapshot
  alias Vxpipe.CallEngine.Speech.Session

  @maximum_contexts 16

  def new, do: %{current: nil, accepted: %{}}

  def accepted_fingerprint(state, context) when is_reference(context),
    do: Map.fetch(state.response_origins.accepted, context)

  def accepted_fingerprint(_state, _context), do: :error

  def current?(state, fingerprint) do
    case fingerprint(state) do
      {:ok, ^fingerprint} -> true
      _other -> false
    end
  end

  def tool_fingerprint(state, context) do
    case accepted_fingerprint(state, context) do
      {:ok, stored} -> Map.drop(stored, [:epoch, :lifecycle_revision])
      :error -> nil
    end
  end

  def current_tool_fingerprint?(state, stored) when is_map(stored) do
    case fingerprint(state, true) do
      {:ok, current} -> Map.drop(current, [:epoch, :lifecycle_revision]) == stored
      _unavailable -> false
    end
  end

  def current_tool_fingerprint?(_state, _stored), do: false

  def submit(state, operation) do
    case prepare(state, operation) do
      {:ok, state, context, fingerprint} ->
        result = dispatch(state.session, operation, options(context))
        {result, if(accepted?(result), do: accept(state, context, fingerprint), else: state)}

      {:error, _reason} = error ->
        {error, state}
    end
  end

  defp prepare(%{held?: true, descriptor: %{hold: :stop}}, {:tool_result, _, _}),
    do: {:error, :held}

  defp prepare(%{descriptor: %{response_start?: true}} = state, operation) do
    allow_held? = state.descriptor.hold == :mute and match?({:tool_result, _, _}, operation)

    with {:ok, fingerprint} <- fingerprint(state, allow_held?) do
      candidate(state, fingerprint)
    end
  end

  defp prepare(state, _operation), do: {:ok, state, nil, nil}

  defp candidate(%{response_origins: origin} = state, fingerprint) do
    case origin.current do
      context when is_reference(context) ->
        if Map.get(origin.accepted, context) == fingerprint,
          do: {:ok, state, context, fingerprint},
          else: new_candidate(state, fingerprint)

      _other ->
        new_candidate(state, fingerprint)
    end
  end

  defp new_candidate(state, fingerprint) do
    state = prune(state, fingerprint)

    if map_size(state.response_origins.accepted) < @maximum_contexts,
      do: {:ok, state, make_ref(), fingerprint},
      else: {:error, :busy}
  end

  # Drop accepted contexts whose fingerprint is no longer current. This runs only
  # when a fresh candidate context is needed, the one point where capacity
  # matters. A queued response is re-checked against its own stored fingerprint,
  # so dropping a non-current context rejects nothing that was not already
  # rejected; it only frees capacity.
  defp prune(state, current) do
    origins = state.response_origins

    {kept, dropped} =
      Enum.split_with(origins.accepted, fn {_context, stored} -> stored == current end)

    case Enum.map(dropped, &elem(&1, 0)) do
      [] ->
        %{state | response_origins: %{origins | accepted: Map.new(kept)}}

      contexts ->
        # Drop the capability's copy only after the channel confirms retirement,
        # so a failed call is retried at the next prune instead of drifting.
        case Session.retire_response_contexts(state.session, contexts) do
          :ok -> %{state | response_origins: %{origins | accepted: Map.new(kept)}}
          _error -> state
        end
    end
  end

  defp fingerprint(state, allow_held? \\ false) do
    epoch =
      if state.descriptor.hold == :mute,
        do: state.session.generation,
        else: state.input_epoch || direct_epoch(state)

    cond do
      (state.held? or not is_reference(epoch)) and not allow_held? ->
        {:error, :held}

      not present?(state, state.human_id) or not present?(state, state.agent_id) ->
        {:error, :policy_denied}

      not Output.audio_route_permitted?(state, state.human_id, state.agent_id) or
          not Output.audio_route_permitted?(state, state.agent_id, state.human_id) ->
        {:error, :policy_denied}

      true ->
        {:ok,
         %{
           allocation: state.session.generation,
           source: {state.caller_source, state.human_id, state.frame_identity},
           epoch: epoch,
           lifecycle_revision: state.origin_lifecycle_revision,
           origin_policy_revision: state.origin_policy_revision,
           input_interval: interval(state, :audio_input, state.human_id),
           output_interval: interval(state, :audio_output, state.human_id)
         }}
    end
  end

  defp accept(state, nil, _fingerprint), do: state

  defp accept(state, context, fingerprint) do
    origins = state.response_origins

    %{
      state
      | response_origins: %{
          origins
          | current: context,
            accepted: Map.put_new(origins.accepted, context, fingerprint)
        }
    }
  end

  defp accepted?(:ok), do: true
  defp accepted?({:ok, _handle}), do: true
  defp accepted?(_result), do: false

  defp options(nil), do: []
  defp options(context), do: [response_context: context]

  defp dispatch(session, {:audio, pcm}, options), do: Session.push_audio(session, pcm, options)
  defp dispatch(session, {:text, text}, options), do: Session.push_text(session, text, options)

  defp dispatch(session, {:platform_event, input}, options),
    do: Session.platform_event(session, input, options)

  defp dispatch(session, {:opening, opening}, options),
    do: Session.begin_opening(session, opening, options)

  defp dispatch(session, {:activity, boundary}, options),
    do: Session.input_activity(session, boundary, options)

  defp dispatch(session, {:tool_result, call, result}, options),
    do: Session.send_tool_result(session, call, result, options)

  defp direct_epoch(%{input_required?: false, session: session}), do: session.generation
  defp direct_epoch(_state), do: nil

  defp present?(%{input_policy: nil}, _participant), do: true

  defp present?(%{input_policy: %Snapshot{} = policy}, participant),
    do: MapSet.member?(policy.present_participant_ids, participant)

  defp interval(%{input_policy: nil, policy_revision: revision}, _scope, _participant),
    do: revision

  defp interval(state, scope, participant),
    do: Snapshot.interval(state.input_policy, scope, participant)
end
