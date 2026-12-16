defmodule Vxpipe.CallEngine.Capability.SpeechToSpeech.DataEvents do
  @moduledoc "Admits an engine event once on the selected speech allocation."
  alias Vxpipe.CallEngine.Capability.SpeechToSpeech.ResponseOrigins

  def dispatch(%{notice: notice, input: input}, state) do
    previous = Map.get(state.data_events, notice.event_id)

    {result, next} =
      case admission(current?(state, notice), previous, idle?(state)) do
        :submit -> submit(state, input, notice.event_id)
        result -> {result, state}
      end

    send(state.owner, {:vxpipe_data_dispatch, self(), notice.event_id, result})
    {:noreply, next}
  end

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
      map_size(state.tool_calls) == 0 and map_size(state.caller_turns) == 0 and
      MapSet.size(state.input_turns) == 0 and is_nil(state.external_activity_origin) and
      state.activity_admission == :idle
  end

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
