defmodule Vxpipe.CallEngine.RoomAuthority.State do
  @moduledoc false

  alias Vxpipe.CallEngine.Archive.Recorder
  alias Vxpipe.CallEngine.Room.Snapshot
  alias Vxpipe.CallEngine.RoomAuthority.FirstMessage

  @enforce_keys [
    :archive_recorder,
    :call_lifecycle,
    :first_message,
    :media_policy_authority,
    :room_mixer,
    :transcript_router,
    :snapshot,
    :speech_to_text_runtime,
    :startup_ready?,
    :text_capability_required?
  ]
  defstruct @enforce_keys ++
              [
                entry_run: nil,
                startup: nil,
                outgoing_call: nil,
                outgoing_admission: nil,
                media_policy_monitor: nil,
                recording: nil,
                connection_monitors: %{},
                connections: %{},
                participant_transfer_runtime: nil,
                accepted_staff: nil,
                activated_agent_participant_ids: MapSet.new(),
                pending_participant_transfer: nil,
                transfer_verdicts: %{},
                action_announcement: nil,
                agent_turns: %{},
                idle_wait: nil,
                data_wait: nil,
                data_retry: nil,
                data_messages: %{},
                retired_data_cues: MapSet.new(),
                data_playback: nil,
                data_deadlines: %{},
                data_admissions: %{},
                data_deliveries: %{},
                data_events: [],
                data_dispatch: nil,
                data_event_timer: nil,
                background_tool_calls: %{},
                pending_agent_teardowns: %{},
                pending_connection_promotions: %{},
                committed_departures: MapSet.new(),
                held_participant_ids: MapSet.new(),
                next_sequence: 1,
                participant_monitors: %{},
                participant_supervisors: %{},
                participant_ids: MapSet.new(),
                participant_roles: %{},
                readiness_options: [],
                speech_to_text_monitors: %{},
                text_capability: nil,
                text_to_speech_capability: nil,
                text_to_speech_runtime: nil,
                speech_to_speech_capability: nil,
                speech_to_speech_monitor: nil,
                speech_to_speech_runtime: nil,
                speech_to_speech_ready?: false,
                speech_to_speech_recovery: nil,
                source_cutover: nil,
                speech_to_speech_policy_revision: 0,
                sts_turns: %{},
                sts_hangup: nil,
                sts_output_sequence: 0,
                sts_caller_turns: %{},
                sts_trigger: nil,
                sts_last_input: nil,
                sts_caller_sequence: 0,
                sts_tool_calls: %{},
                sts_tool_sequence: 0
              ]

  @type t :: %__MODULE__{
          archive_recorder: Recorder.t(),
          participant_transfer_runtime:
            nil | Vxpipe.CallEngine.RoomAuthority.ParticipantTransfer.Runtime.t(),
          accepted_staff:
            nil
            | %{
                connection_id: String.t(),
                participant_id: String.t(),
                outbound_leg: nil | Vxpipe.CallEngine.Telephony.OutboundLegHandle.t(),
                hung_up?: boolean()
              },
          activated_agent_participant_ids: MapSet.t(String.t()),
          call_lifecycle: nil | pid(),
          connection_monitors: %{optional(reference()) => String.t()},
          connections: map(),
          first_message: FirstMessage.t(),
          media_policy_authority: nil | pid(),
          media_policy_monitor: nil | reference(),
          recording:
            nil | %{clock: (-> integer()), token: reference(), report_failure: (-> :ok) | nil},
          agent_turns: map(),
          action_announcement: nil | Vxpipe.CallEngine.RoomAuthority.ActionAnnouncement.t(),
          background_tool_calls: map(),
          next_sequence: pos_integer(),
          room_mixer: nil | pid(),
          transcript_router: nil | pid(),
          pending_participant_transfer:
            nil
            | Vxpipe.CallEngine.RoomAuthority.ParticipantTransfer.Pending.t(),
          transfer_verdicts: %{optional({String.t(), String.t()}) => map()},
          pending_agent_teardowns: %{optional(pid()) => map()},
          pending_connection_promotions: %{optional(String.t()) => map()},
          participant_monitors: %{optional(reference()) => String.t()},
          participant_supervisors: %{
            optional(String.t()) => Vxpipe.CallEngine.ParticipantSupervisor.ref()
          },
          participant_ids: MapSet.t(String.t()),
          participant_roles: %{optional(String.t()) => atom()},
          readiness_options: keyword(),
          snapshot: Snapshot.t(),
          speech_to_text_runtime: map(),
          entry_run: nil | Vxpipe.CallEngine.RoomAuthority.Entry.t(),
          startup: nil | map(),
          startup_ready?: boolean(),
          text_capability_required?: boolean(),
          speech_to_text_monitors: %{optional(reference()) => String.t()},
          text_capability: nil | map(),
          text_to_speech_capability: nil | map(),
          text_to_speech_runtime: nil | Vxpipe.CallEngine.TextToSpeechRuntime.t(),
          speech_to_speech_capability: nil | map(),
          speech_to_speech_monitor: nil | reference(),
          speech_to_speech_runtime: nil | Vxpipe.CallEngine.SpeechToSpeechRuntime.t(),
          speech_to_speech_ready?: boolean(),
          speech_to_speech_recovery:
            nil | %{connection_id: String.t(), connection: pid(), track: map()},
          source_cutover: nil | map(),
          speech_to_speech_policy_revision: non_neg_integer(),
          sts_turns: map(),
          sts_hangup: map() | nil,
          sts_output_sequence: non_neg_integer(),
          sts_caller_turns: map(),
          sts_trigger: struct() | nil,
          sts_last_input: nil | atom() | String.t() | {:recognizing, String.t()},
          sts_caller_sequence: non_neg_integer(),
          sts_tool_calls: map(),
          sts_tool_sequence: non_neg_integer()
        }

  @spec new(
          Recorder.t(),
          Snapshot.t(),
          map(),
          FirstMessage.t(),
          nil | pid(),
          nil | pid(),
          nil | pid(),
          nil | pid()
        ) :: t()
  def new(
        %Recorder{} = archive_recorder,
        %Snapshot{} = snapshot,
        speech_to_text_runtime,
        %FirstMessage{} = first_message \\ FirstMessage.completed(),
        call_lifecycle \\ nil,
        media_policy_authority \\ nil,
        transcript_router \\ nil,
        room_mixer \\ nil
      ) do
    %__MODULE__{
      archive_recorder: archive_recorder,
      call_lifecycle: call_lifecycle,
      first_message: first_message,
      media_policy_authority: media_policy_authority,
      room_mixer: room_mixer,
      transcript_router: transcript_router,
      snapshot: snapshot,
      speech_to_text_runtime: speech_to_text_runtime,
      startup_ready?: is_nil(call_lifecycle),
      text_capability_required?: true
    }
  end

  # A lookup holds caller input but leaves the agent free to announce it.
  def caller_input_held?(state, participant_id),
    do: waiting_for_data?(state) or conversation_held?(state, participant_id)

  def waiting_for_data?(state) do
    wait = state.data_wait || (state.data_playback && state.data_playback.wait)

    wait != nil and
      wait.activation_id ==
        Vxpipe.CallEngine.RoomAuthority.VariableUpdates.activation(state, wait)
  end

  def conversation_held?(%{action_announcement: pending}, _participant_id)
      when not is_nil(pending),
      do: true

  def conversation_held?(state, participant_id),
    do: MapSet.member?(state.held_participant_ids, participant_id)

  @doc false
  def active_participant(%__MODULE__{entry_run: %{binding: binding}}), do: binding

  def active_participant(
        %__MODULE__{
          participant_transfer_runtime: %{plan: plan},
          startup_ready?: true
        } = state
      ) do
    with {id, activation, capability} when is_pid(capability) <- active_binding(state) do
      Enum.find_value(plan.participants, fn {_key, participant} ->
        if participant.participant_id == id, do: {participant, activation, capability}
      end)
    else
      _ -> nil
    end
  end

  def active_participant(%__MODULE__{}), do: nil

  defp active_binding(%{accepted_staff: %{connection_id: id, participant_id: staff}} = state) do
    case Map.get(state.connections, id) do
      %{admission: :main, participant_id: ^staff, pid: pid} -> {staff, nil, pid}
      _ -> nil
    end
  end

  defp active_binding(%{
         text_capability: %{participant_id: id, activation_id: activation, pid: pid}
       }),
       do: {id, activation, GenServer.whereis(pid)}

  defp active_binding(%{
         speech_to_speech_runtime: %{participant_id: id, activation_id: activation},
         speech_to_speech_capability: %{participant_id: id, pid: pid}
       }),
       do: {id, activation, pid}

  defp active_binding(_state), do: nil
end
