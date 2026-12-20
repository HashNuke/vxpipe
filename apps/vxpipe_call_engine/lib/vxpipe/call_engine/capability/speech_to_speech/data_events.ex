defmodule Vxpipe.CallEngine.Capability.SpeechToSpeech.DataEvents do
  @moduledoc "Admits an engine event once on the selected speech allocation."
  alias Vxpipe.CallEngine.Capability.SpeechToSpeech.{DataOutput, ResponseOrigins}
  alias Vxpipe.CallEngine.DataRequest.Notice

  @doc false
  def gate(_, id, :begin), do: id
  def gate(id, id, :end), do: nil
  def gate(current, _, _), do: current

  def claim(state, owner, activation, id) do
    if state.owner == owner and state.activation_id == activation and
         not state.held? and caller_idle?(state) and decoder_idle?(state) and
         DataOutput.available?(state) do
      {:reply, true, %{state | data_wait_id: id || state.data_wait_id}}
    else
      {:reply, false, state}
    end
  end

  # A local decoder may already own the start of an utterance, before
  # producing any transcript or even a provider onset event.
  defp decoder_idle?(state) do
    if function_exported?(state.provider, :caller_input_idle?, 1) do
      pid = Vxpipe.CallEngine.Speech.Session.provider(state.session)
      is_pid(pid) and state.provider.caller_input_idle?(pid)
    else
      true
    end
  catch
    :exit, _ -> false
  end

  def dispatch(%{notice: notice, input: input}, state) do
    previous = Map.get(state.data_events, notice.event_id)

    {result, next} =
      case admission(current?(state, notice), previous, idle?(state)) do
        :submit -> submit(state, input, notice.event_id)
        result -> {result, state}
      end

    # Track playout without engaging the input gate. The caller can still
    # interrupt a proposed retry before the next request is made.
    next =
      if track_retry?(previous, result, Notice.scheduled?(notice)),
        do: %{next | data_retry_id: notice.event_id},
        else: next

    send(state.owner, {:vxpipe_data_dispatch, self(), notice.event_id, result})
    {:noreply, next}
  end

  # Replaying a lost acknowledgement must not rearm a finished notice.
  @doc false
  def track_retry?(nil, :started, true), do: true
  def track_retry?(_, _, _), do: false

  @doc false
  def admission(false, _, _), do: :stale
  def admission(true, :started, _), do: :started
  def admission(true, :lost, _), do: :lost
  def admission(true, nil, false), do: :deferred
  def admission(true, nil, true), do: :submit

  defp current?(state, notice) do
    state.agent_id == notice.participant_id and state.human_id == notice.caller_id and
      state.activation_id == notice.activation_id and
      state.frame_identity.incarnation_id == notice.incarnation_id and
      state.frame_identity.connection_id == elem(notice.connection, 0)
  end

  # Providers guard accepted input until the first response. The stricter
  # transfer cutover check rejects even trailing silence on some adapters.
  defp idle?(state) do
    not state.held? and not state.opening_playing? and state.readiness == :ready and
      is_nil(state.active_output) and state.pending_turns == [] and
      map_size(state.tool_calls) == 0 and is_nil(state.data_wait_id) and caller_idle?(state)
  end

  defp caller_idle?(state) do
    caller_idle?(
      map_size(state.caller_turns),
      MapSet.size(state.input_turns),
      state.external_activity_origin,
      state.activity_admission
    )
  end

  @doc false
  def caller_idle?(0, 0, nil, activity), do: activity in [:idle, :suppressed]
  def caller_idle?(_, _, _, _), do: false

  defp submit(state, input, id) do
    {result, next} = ResponseOrigins.submit(state, {:platform_event, input})
    submitted(result, next, id)
  end

  # Only an explicit refusal is safe to retry. Once the provider could
  # have seen a request, consuming its ID prevents ambiguous replay.
  @doc false
  def submitted({:error, reason}, state, _) when reason in [:busy, :held], do: {:deferred, state}

  def submitted(result, state, id) do
    outcome = completion(result)
    {outcome, %{state | data_events: Map.put(state.data_events, id, outcome)}}
  end

  @doc false
  def completion(:ok), do: :started
  def completion(_), do: :lost
end
