defmodule Vxpipe.Gateway.WebRTC.Connection do
  @moduledoc false

  use GenServer

  @behaviour Vxpipe.CallEngine.Readiness.Adapter

  alias ExWebRTC.{DataChannel, MediaStreamTrack, PeerConnection, SessionDescription}
  alias Vxpipe.CallEngine
  alias Vxpipe.CallEngine.Command.{AttachConnection, SendText}
  alias Vxpipe.CallEngine.ConnectionAttachment
  alias Vxpipe.CallEngine.Error
  alias Vxpipe.CallEngine.Readiness.Resource
  alias Vxpipe.Gateway.AudioQuality.Observer
  alias Vxpipe.Gateway.Media.STSInput
  alias Vxpipe.Gateway.WebRTC.Connection.Readiness
  alias Vxpipe.Gateway.WebRTC.Connection.SourceAudio
  alias Vxpipe.Gateway.WebRTC.Connection.SourceCutover
  alias Vxpipe.Gateway.WebRTC.SourceReceiver

  alias Vxpipe.CallEngine.Event.{
    AgentSpeechProgressed,
    AgentSpeechStarted,
    AgentTurnCompleted,
    AgentTurnFailed,
    AgentTurnInterrupted,
    ParticipantTranscription,
    ParticipantTurnCompleted,
    ParticipantTurnStarted,
    TextOutput,
    ToolCallCancelled,
    ToolCallCompleted,
    ToolCallFailed,
    ToolCallStarted
  }

  alias Vxpipe.Gateway.RTVI.{ToolProjection, TurnState}

  alias Vxpipe.Gateway.WebRTC.{
    ConnectionPeerSupervisor,
    SmallWebRTCSignalling,
    SpeechInput,
    TransferSideband
  }

  alias Vxpipe.Gateway.RTVI.Codec, as: RTVICodec

  @call_timeout 10_000
  @command_timeout_seconds 5
  @peer_left_grace_ms 250

  def start_link(options) do
    connection_id = Keyword.fetch!(options, :connection_id)
    GenServer.start_link(__MODULE__, options, name: via(:connection, connection_id))
  end

  def child_spec(options) do
    %{
      id: {__MODULE__, Keyword.fetch!(options, :connection_id)},
      start: {__MODULE__, :start_link, [options]},
      restart: :temporary
    }
  end

  def negotiate(connection_id, %SessionDescription{} = offer) do
    call(connection_id, {:negotiate, offer})
  end

  def add_ice_candidates(connection_id, candidates) when is_list(candidates) do
    call(connection_id, {:add_ice_candidates, candidates})
  end

  def prepare_transfer_media(connection_id, attempt_id),
    do: call(connection_id, {:vxpipe_prepare_transfer_media, attempt_id})

  @impl true
  def readiness(connection), do: Readiness.readiness(connection, :output)

  @impl true
  def readiness_binding(%Resource{kind: :media_connection, instance: connection}),
    do: readiness(connection)

  def readiness_binding(%Resource{kind: :media_input, instance: connection}),
    do: input_readiness(connection)

  def readiness_binding(_invalid), do: {:error, :unavailable}

  def input_readiness(connection), do: Readiness.readiness(connection, :input)
  def input_track(connection), do: Readiness.input_track(connection)

  def speech_track(connection, track) do
    GenServer.call(connection, {:speech_track, track}, 1_000)
  catch
    :exit, _reason -> {:error, :unavailable}
  end

  def readiness_resources(connection, options \\ []), do: Readiness.resources(connection, options)

  def speech_to_speech_track(connection, track) do
    GenServer.call(connection, {:speech_to_speech_track, track}, 1_000)
  catch
    :exit, _reason -> {:error, :unavailable}
  end

  @impl true
  def init(options) do
    connection_id = Keyword.fetch!(options, :connection_id)
    session = Keyword.fetch!(options, :session)
    admission_monitor = if session.admission_owner, do: Process.monitor(session.admission_owner)
    source_epoch = make_ref()

    with {:ok, attach_command} <- attach_command(connection_id, session),
         {:ok, source_receiver} <-
           ConnectionPeerSupervisor.start_source_receiver(connection_id, self(), source_epoch),
         {:ok, peer_connection} <-
           ConnectionPeerSupervisor.start_peer(
             connection_id,
             source_receiver,
             Keyword.fetch!(options, :ice_servers)
           ),
         :ok <- SourceReceiver.bind_peer(source_receiver, peer_connection, 1_000),
         {:ok, output_track} <- add_output_track(peer_connection),
         {:ok, audio_egress, native_egress} <-
           ConnectionPeerSupervisor.start_audio_egress(
             connection_id,
             peer_connection,
             output_track.id,
             Keyword.fetch!(options, :maximum_audio_packets),
             tenant_id: session.tenant_id,
             room_id: session.room_id,
             incarnation_id: session.incarnation_id,
             participant_id: session.participant_id
           ),
         {:ok, %ConnectionAttachment{} = attachment} <-
           CallEngine.attach_connection(attach_command, audio_egress, true),
         {:ok, room_audio_ingress} <-
           ConnectionPeerSupervisor.start_room_audio_ingress(
             connection_id,
             attachment,
             [
               tenant_id: session.tenant_id,
               room_id: session.room_id,
               incarnation_id: session.incarnation_id,
               participant_id: session.participant_id
             ],
             jitter_latency_ms: Keyword.fetch!(options, :audio_jitter_latency_ms)
           ),
         {:ok, room_audio_egress} <-
           ConnectionPeerSupervisor.start_room_audio_egress(
             connection_id,
             attachment,
             [
               tenant_id: session.tenant_id,
               room_id: session.room_id,
               incarnation_id: session.incarnation_id,
               participant_id: session.participant_id
             ],
             audio_egress
           ) do
      {:ok,
       %{
         candidate_gathering_timeout_ms: Keyword.fetch!(options, :candidate_gathering_timeout_ms),
         attachment: attachment,
         private_media: nil,
         attach_command: attach_command,
         audio_egress: audio_egress,
         native_egress: native_egress,
         audio_tracks: %{},
         speech_input: nil,
         sts_input: nil,
         audio_jitter_latency_ms: Keyword.fetch!(options, :audio_jitter_latency_ms),
         connection_id: connection_id,
         media_readiness_resource:
           Resource.new(
             :media_connection,
             {:participant, session.participant_id},
             __MODULE__,
             {session.tenant_id, session.room_id, session.incarnation_id, session.participant_id,
              peer_connection, output_track.id},
             binding: connection_id
           ),
         negotiation_revision: 0,
         quality: nil,
         output_track_id: output_track.id,
         peer_connection: peer_connection,
         source_receiver: source_receiver,
         source_epoch: source_epoch,
         source_gate: nil,
         source_monitor: Process.monitor(source_receiver),
         peer_monitor: Process.monitor(peer_connection),
         room_monitor: attachment.room_monitor,
         room_audio_egress: room_audio_egress,
         room_audio_ingress: room_audio_ingress,
         rtvi_channel_ref: nil,
         rtvi_turn_state: TurnState.new(),
         call_ready?: false,
         pending_client_ready: nil,
         session: session,
         admission_monitor: admission_monitor,
         sideband_channel_ref: nil,
         transfer_media_ready?: false,
         transfer_preparation_sent?: false,
         transfer_acceptance_ready?: false
       }}
    else
      _error -> {:stop, :connection_attachment_failed}
    end
  end

  @impl true
  def handle_call({:prepare_sts_handoff, scope, track, ingress}, _from, state) do
    case STSInput.prepare_handoff(state, scope, track, ingress, :webrtc) do
      {:ok, prepared} -> {:reply, :ok, prepared}
      {:error, _reason} = error -> {:reply, error, state}
    end
  end

  def handle_call({:speech_to_speech_track, track}, _from, state) do
    case STSInput.prepare(state.attachment, track, state.sts_input, :webrtc) do
      {:ok, output, input} -> {:reply, {:ok, output}, %{state | sts_input: input}}
      {:error, _reason} = error -> {:reply, error, state}
    end
  end

  def handle_call({:speech_track, track}, _from, state) do
    case SpeechInput.prepare(state.attachment, track, state.speech_input) do
      {:ok, output, input} -> {:reply, {:ok, output}, %{state | speech_input: input}}
      {:error, _reason} = error -> {:reply, error, state}
    end
  end

  def handle_call({:vxpipe_handoff_gate, action, scope}, {caller, _}, state) do
    case Vxpipe.Gateway.Media.HandoffGate.control(action, scope, caller, state) do
      {:ok, state} -> {:reply, :ok, state}
      {:error, reason} -> {:reply, {:error, reason}, state}
    end
  end

  def handle_call({:vxpipe_sts_source_hold, scope}, {caller, _}, state) do
    case SourceCutover.hold(scope, caller, state) do
      {:ok, receipt, state} -> {:reply, {:ok, receipt}, state}
      {:error, reason, state} -> {:reply, {:error, reason}, state}
    end
  end

  def handle_call({:vxpipe_sts_source_arm, scope}, {caller, _}, state) do
    case SourceCutover.arm(scope, caller, state) do
      {:ok, epoch, state} -> {:reply, {:ok, epoch}, state}
      {:error, reason, state} -> {:reply, {:error, reason}, state}
    end
  end

  def handle_call({:vxpipe_prepare_transfer_media, attempt_id}, _from, state) do
    options = [
      engine: CallEngine,
      supervisor: ConnectionPeerSupervisor,
      input_pipeline: Vxpipe.Gateway.WebRTC.AudioPipeline,
      input_options: [jitter_latency: state.audio_jitter_latency_ms],
      output: state.audio_egress
    ]

    case Vxpipe.Gateway.Media.PrivateMedia.prepare(state, attempt_id, options) do
      {:ok, receipt, state} -> {:reply, {:ok, receipt}, state}
      {:error, reason} -> {:reply, {:error, reason}, state}
      {:stop, reason} -> {:stop, :shutdown, {:error, reason}, state}
    end
  end

  def handle_call(:vxpipe_connection_readiness, _from, state) do
    binding =
      Vxpipe.Gateway.Media.ConnectionReadiness.binding(
        state,
        __MODULE__,
        Readiness.binding(state),
        state.audio_egress
      )

    {:reply, {:ok, binding}, state}
  end

  def handle_call(:media_readiness_binding, _from, state) do
    {:reply, {:ok, Readiness.binding(state)}, state}
  end

  def handle_call({:negotiate, offer}, _from, state) do
    reply = negotiate_peer(state.peer_connection, offer, state.candidate_gathering_timeout_ms)

    quality =
      case reply do
        {:ok, _} ->
          if state.negotiation_revision > 0,
            do: send(state.native_egress, :vxpipe_audio_quality_renegotiated)

          Observer.finish(state.quality)

          SourceAudio.observe(
            state.session,
            state.connection_id,
            state.peer_connection,
            state.output_track_id
          )

        _ ->
          state.quality
      end

    {:reply, reply,
     %{state | negotiation_revision: state.negotiation_revision + 1, quality: quality}}
  end

  def handle_call({:add_ice_candidates, candidates}, _from, state) do
    result =
      Enum.reduce_while(candidates, :ok, fn candidate, :ok ->
        case PeerConnection.add_ice_candidate(state.peer_connection, candidate) do
          :ok -> {:cont, :ok}
          {:error, reason} -> {:halt, {:error, reason}}
        end
      end)

    {:reply, result, state}
  end

  @impl true
  def handle_info(
        {:vxpipe_transfer_pending, monitor, authority, attempt_id},
        %{room_monitor: monitor} = state
      ) do
    case Vxpipe.Gateway.Media.HandoffGate.pending(
           state,
           authority,
           attempt_id,
           state.audio_egress
         ) do
      {:ok, state} -> {:noreply, state}
      {:error, _reason} -> {:stop, :shutdown, state}
    end
  end

  def handle_info(
        {:ex_webrtc, peer_connection, {:track, %MediaStreamTrack{kind: :audio} = track}},
        %{peer_connection: peer_connection} = state
      ) do
    audio_tracks =
      Map.put(state.audio_tracks, track.id, SourceAudio.track_codecs(peer_connection, track.id))

    {:noreply, %{state | audio_tracks: audio_tracks}}
  end

  def handle_info({:vxpipe_webrtc_source, _receiver, _epoch, _at, _raw} = message, state),
    do: SourceAudio.source(message, state)

  def handle_info({:ex_webrtc, _peer, {:rtp, _track, _rid, _packet}} = message, state),
    do: SourceAudio.peer(message, state)

  def handle_info({:ex_webrtc, peer, {:rtcp, packets}}, %{peer_connection: peer} = state) do
    Enum.each(packets, fn {_track, report} -> Observer.rtcp(state.quality, report) end)
    {:noreply, state}
  end

  # Media owners can exit together when a room closes. Keep the existing peer-left
  # grace after the first notification so queued terminal progress can reach the
  # client; an already-dead transport still ends the connection immediately.
  def handle_info(
        {:DOWN, monitor, :process, _pid, _reason},
        %{peer_left_timeout_token: token, peer_monitor: peer_monitor} = state
      )
      when is_reference(token) and monitor != peer_monitor,
      do: {:noreply, state}

  def handle_info(
        {:DOWN, monitor, :process, _pid, _reason},
        %{handoff_gate: %{monitor: monitor}} = state
      ),
      do: leave_peer(state)

  def handle_info(
        {:DOWN, monitor, :process, receiver, _reason},
        %{source_monitor: monitor, source_receiver: receiver} = state
      ),
      do: {:stop, :shutdown, state}

  def handle_info({:ex_webrtc, peer_connection, {:data_channel, %DataChannel{} = channel}}, state)
      when peer_connection == state.peer_connection do
    state = remember_data_channel(channel, state)
    {:noreply, state}
  end

  def handle_info(
        {:ex_webrtc, peer_connection, {:data, channel_ref, payload}},
        %{peer_connection: peer_connection, rtvi_channel_ref: channel_ref} = state
      ) do
    case RTVICodec.handle(payload) do
      {:reply, reply} ->
        :ok = PeerConnection.send_data(peer_connection, channel_ref, reply)
        {:noreply, state}

      {:command, {:client_ready, id}} ->
        if state.call_ready? do
          :ok =
            PeerConnection.send_data(peer_connection, channel_ref, RTVICodec.encode_bot_ready(id))

          {:noreply, state}
        else
          {:noreply, %{state | pending_client_ready: id}}
        end

      {:command, {:send_text, input}} ->
        submit_text(input, state)
        {:noreply, state}

      :ignore ->
        {:noreply, state}
    end
  end

  def handle_info(
        {:ex_webrtc, peer_connection, {:data, channel_ref, payload}},
        %{peer_connection: peer_connection, sideband_channel_ref: channel_ref} = state
      ) do
    state_reply(TransferSideband.handle_data(payload, state))
  end

  def handle_info(
        {:ex_webrtc, peer_connection, {:data_channel_state_change, channel_ref, :open}},
        %{peer_connection: peer_connection, sideband_channel_ref: channel_ref} = state
      ) do
    {:noreply, TransferSideband.channel_opened(state)}
  end

  def handle_info(
        {:ex_webrtc, peer_connection, {:data_channel_state_change, channel_ref, :closed}},
        %{peer_connection: peer_connection} = state
      )
      when channel_ref == state.rtvi_channel_ref or channel_ref == state.sideband_channel_ref do
    {:stop, :shutdown, state}
  end

  def handle_info(
        {:ex_webrtc, peer_connection, {:connection_state_change, :connected}},
        %{peer_connection: peer_connection} = state
      ) do
    state_reply(TransferSideband.media_connected(state))
  end

  def handle_info(
        {:ex_webrtc, peer_connection, {:connection_state_change, connection_state}},
        %{peer_connection: peer_connection} = state
      )
      when connection_state in [:closed, :failed] do
    {:stop, :shutdown, state}
  end

  def handle_info(
        {:DOWN, monitor, :process, _pid, _reason},
        %{admission_monitor: monitor} = state
      ),
      do: {:stop, :shutdown, state}

  def handle_info(
        {:DOWN, peer_monitor, :process, _pid, _reason},
        %{peer_monitor: peer_monitor} = state
      ) do
    {:stop, :shutdown, state}
  end

  def handle_info(
        {:DOWN, room_monitor, :process, _pid, _reason},
        %{room_monitor: room_monitor} = state
      ) do
    leave_peer(state)
  end

  def handle_info(
        {:vxpipe_peer_left_timeout, token},
        %{peer_left_timeout_token: token} = state
      ) do
    {:stop, :shutdown, state}
  end

  def handle_info(
        {:vxpipe_event, %TextOutput{connection_id: connection_id} = event},
        %{connection_id: connection_id} = state
      ) do
    {:noreply, project_turn_event(event, state)}
  end

  def handle_info(
        {:vxpipe_event, %TextOutput{} = event},
        %{attachment: %ConnectionAttachment{admission: :main}, session: session} = state
      )
      when event.tenant_id == session.tenant_id and event.room_id == session.room_id and
             event.incarnation_id == session.incarnation_id do
    # Transcript routing may include other listeners; spoken-turn progress belongs
    # to the originating connection and must not occupy this listener's turn queue.
    send_event(event, state)
    {:noreply, state}
  end

  def handle_info(
        {:vxpipe_event, %AgentSpeechStarted{connection_id: connection_id} = event},
        %{connection_id: connection_id} = state
      ) do
    {:noreply, project_turn_event(event, state)}
  end

  def handle_info(
        {:vxpipe_event, %AgentSpeechProgressed{connection_id: connection_id} = event},
        %{connection_id: connection_id} = state
      ) do
    {:noreply, project_turn_event(event, state)}
  end

  def handle_info(
        {:vxpipe_event, %AgentTurnCompleted{connection_id: connection_id} = event},
        %{connection_id: connection_id} = state
      ) do
    {:noreply, project_turn_event(event, state)}
  end

  def handle_info(
        {:vxpipe_event, %AgentTurnInterrupted{connection_id: connection_id} = event},
        %{connection_id: connection_id} = state
      ) do
    {:noreply, project_turn_event(event, state)}
  end

  def handle_info(
        {:vxpipe_event, %AgentTurnFailed{connection_id: connection_id} = event},
        %{connection_id: connection_id} = state
      ) do
    send_event(event, state)
    {:noreply, state}
  end

  def handle_info(
        {:vxpipe_event, event},
        %{connection_id: connection_id} = state
      )
      when event.__struct__ in [
             ToolCallStarted,
             ToolCallCompleted,
             ToolCallFailed,
             ToolCallCancelled
           ] and event.connection_id == connection_id do
    send_tool_event(event, state)
    {:noreply, state}
  end

  def handle_info(
        {:vxpipe_event, %ParticipantTurnStarted{connection_id: connection_id} = event},
        %{connection_id: connection_id} = state
      ) do
    send_event(event, state)
    {:noreply, state}
  end

  def handle_info(
        {:vxpipe_event, %ParticipantTranscription{} = event},
        %{attachment: %ConnectionAttachment{admission: :main}, session: session} = state
      )
      when event.tenant_id == session.tenant_id and event.room_id == session.room_id and
             event.incarnation_id == session.incarnation_id do
    send_event(event, state)
    {:noreply, state}
  end

  def handle_info(
        {:vxpipe_event, %ParticipantTurnCompleted{connection_id: connection_id} = event},
        %{connection_id: connection_id} = state
      ) do
    send_event(event, state)
    {:noreply, state}
  end

  def handle_info({:vxpipe_transfer_progress, attempt_id, progress}, state) do
    TransferSideband.send_progress(attempt_id, progress, state)
    send_encoded(RTVICodec.encode_transfer_progress(attempt_id, progress), state)
    {:noreply, state}
  end

  def handle_info({:vxpipe_transfer_active, attempt_id}, state) do
    TransferSideband.send_active(attempt_id, state)
    {:noreply, state}
  end

  def handle_info({:vxpipe_transfer_acceptance_ready, attempt_id}, state) do
    {:noreply, TransferSideband.acceptance_ready(attempt_id, state)}
  end

  def handle_info(
        {:vxpipe_startup_speech, monitor},
        %{attachment: %{room_monitor: monitor}} = state
      ) do
    command = %{state.attach_command | deadline: DateTime.add(DateTime.utc_now(), 5, :second)}

    case CallEngine.activate_speech_to_text(command) do
      {:ok, ingress} ->
        {:noreply, %{state | attachment: %{state.attachment | media_ingress: ingress}}}

      _failed ->
        {:stop, :shutdown, state}
    end
  end

  def handle_info({:vxpipe_call_ready, monitor}, %{room_monitor: monitor} = state) do
    if state.pending_client_ready != nil do
      :ok =
        PeerConnection.send_data(
          state.peer_connection,
          state.rtvi_channel_ref,
          RTVICodec.encode_bot_ready(state.pending_client_ready)
        )
    end

    {:noreply, %{state | call_ready?: true, pending_client_ready: nil}}
  end

  def handle_info({:vxpipe_connection_unavailable, _reason}, state) do
    leave_peer(state)
  end

  def handle_info(
        {:DOWN, reference, :process, _actor, _reason},
        %{private_media: %{monitors: monitors}} = state
      )
      when is_map_key(monitors, reference) do
    {:stop, :shutdown, state}
  end

  def handle_info(
        {:vxpipe_transfer_main_media, attempt_id,
         %ConnectionAttachment{admission: :main} = attachment},
        %{
          attachment: %ConnectionAttachment{
            admission: :transfer_preparation,
            transfer_attempt_id: attempt_id
          }
        } = state
      ) do
    state_reply(TransferSideband.activate_main_media(attempt_id, attachment, state))
  end

  def handle_info({:ex_webrtc, _peer_connection, _event}, state), do: {:noreply, state}

  defp send_event(event, state) do
    with channel_ref when not is_nil(channel_ref) <- state.rtvi_channel_ref,
         {:ok, message} <- RTVICodec.encode_event(event) do
      :ok = PeerConnection.send_data(state.peer_connection, channel_ref, message)
    end
  end

  defp send_tool_event(event, state) do
    with channel_ref when not is_nil(channel_ref) <- state.rtvi_channel_ref,
         {:ok, message} <- ToolProjection.encode(event, state.session.tool_visibility) do
      :ok = PeerConnection.send_data(state.peer_connection, channel_ref, message)
    end
  end

  defp project_turn_event(event, state) do
    {rtvi_turn_state, actions} = TurnState.project(state.rtvi_turn_state, event)
    state = %{state | rtvi_turn_state: rtvi_turn_state}
    Enum.each(actions, &send_turn_action(&1, state))
    state
  end

  defp send_turn_action({:event, event}, state), do: send_event(event, state)

  defp send_turn_action({:spoken_progress, output, event_id, status}, state) do
    send_encoded(RTVICodec.encode_spoken_progress(output, event_id, status), state)
  end

  defp send_turn_action({:interruption_context, event}, state) do
    send_encoded(RTVICodec.encode_interruption_context(event), state)
  end

  defp send_encoded(encoded, state) do
    with channel_ref when not is_nil(channel_ref) <- state.rtvi_channel_ref,
         {:ok, message} <- encoded do
      :ok = PeerConnection.send_data(state.peer_connection, channel_ref, message)
    end
  end

  defp call(connection_id, message) do
    case Registry.lookup(Vxpipe.Gateway.WebRTC.Registry, {:connection, connection_id}) do
      [{connection, _value}] -> GenServer.call(connection, message, @call_timeout)
      [] -> {:error, :connection_not_found}
    end
  end

  defp attach_command(connection_id, session) do
    AttachConnection.new(
      tenant_id: session.tenant_id,
      actor_id: session.actor_id,
      room_id: session.room_id,
      incarnation_id: session.incarnation_id,
      participant_id: session.participant_id,
      connection_id: connection_id,
      deadline: command_deadline()
    )
  end

  defp submit_text(input, state) do
    result =
      with {:ok, command} <-
             SendText.new(
               tenant_id: state.session.tenant_id,
               actor_id: state.session.actor_id,
               room_id: state.session.room_id,
               incarnation_id: state.session.incarnation_id,
               participant_id: state.session.participant_id,
               connection_id: state.connection_id,
               correlation_id: input.id,
               content: input.content,
               run_immediately: input.run_immediately,
               audio_response: input.audio_response,
               deadline: command_deadline()
             ),
           :ok <- CallEngine.send_text(command) do
        :ok
      end

    case result do
      :ok ->
        :ok

      {:error, %Error{}} ->
        reply = RTVICodec.encode_error_response(input.id, "The text input could not be accepted.")
        :ok = PeerConnection.send_data(state.peer_connection, state.rtvi_channel_ref, reply)
    end
  end

  defp remember_data_channel(%DataChannel{label: "chat", ref: channel_ref}, state) do
    %{state | rtvi_channel_ref: channel_ref}
  end

  defp remember_data_channel(%DataChannel{label: "vxpipe", ref: channel_ref}, state) do
    %{state | sideband_channel_ref: channel_ref}
  end

  defp remember_data_channel(%DataChannel{}, state), do: state

  defp signal_peer_left(%{rtvi_channel_ref: nil}), do: :unavailable

  defp signal_peer_left(state) do
    :ok =
      PeerConnection.send_data(
        state.peer_connection,
        state.rtvi_channel_ref,
        SmallWebRTCSignalling.encode_peer_left()
      )

    :sent
  catch
    :exit, _reason -> :unavailable
  end

  defp leave_peer(%{peer_left_timeout_token: token} = state) when is_reference(token),
    do: {:noreply, state}

  defp leave_peer(state) do
    case signal_peer_left(state) do
      :sent -> await_peer_disconnect(state)
      :unavailable -> {:stop, :shutdown, state}
    end
  end

  defp await_peer_disconnect(state) do
    token = make_ref()
    Process.send_after(self(), {:vxpipe_peer_left_timeout, token}, @peer_left_grace_ms)
    {:noreply, Map.put(state, :peer_left_timeout_token, token)}
  end

  defp state_reply({:ok, state}), do: {:noreply, state}
  defp state_reply({:stop, state}), do: {:stop, :shutdown, state}

  defp command_deadline do
    DateTime.add(DateTime.utc_now(), @command_timeout_seconds, :second)
  end

  defp negotiate_peer(peer_connection, offer, gathering_timeout_ms) do
    with :ok <- PeerConnection.set_remote_description(peer_connection, offer),
         {:ok, answer} <- PeerConnection.create_answer(peer_connection),
         :ok <- PeerConnection.set_local_description(peer_connection, answer),
         :ok <- await_candidate_gathering(peer_connection, gathering_timeout_ms),
         %SessionDescription{} = local_description <-
           PeerConnection.get_local_description(peer_connection) do
      {:ok, local_description}
    end
  end

  defp add_output_track(peer_connection) do
    track = MediaStreamTrack.new(:audio)

    case PeerConnection.add_track(peer_connection, track) do
      {:ok, _sender} -> {:ok, track}
      {:error, _reason} = error -> error
    end
  end

  defp await_candidate_gathering(peer_connection, timeout_ms) do
    receive do
      {:ex_webrtc, ^peer_connection, {:ice_gathering_state_change, :complete}} -> :ok
    after
      timeout_ms -> :ok
    end
  end

  defp via(:connection, connection_id) do
    {:via, Registry, {Vxpipe.Gateway.WebRTC.Registry, {:connection, connection_id}}}
  end
end
