defmodule Vxpipe.Gateway.WebRTC.Connection.SourceAudio do
  @moduledoc false

  alias ExRTP.Packet
  alias ExWebRTC.PeerConnection
  alias Vxpipe.Gateway.AudioQuality.Observer
  alias Vxpipe.Gateway.WebRTC.{IncomingAudio, OpusInput}

  def observe(session, connection_id, peer, output_track) do
    Observer.start(session, connection_id, {:webrtc, :opus}, :network,
      sender: fn -> output_ssrc(peer, output_track) end
    )
  end

  # ExWebRTC rewrites the outbound SSRC. Resolve the real sender in the
  # observer once, when an RTCP block first arrives for this negotiation.
  defp output_ssrc(peer, output_track) do
    peer
    |> PeerConnection.get_stats()
    |> Enum.find_value(fn
      {_, %{type: :outbound_rtp, track_identifier: ^output_track, ssrc: ssrc}} -> ssrc
      _ -> nil
    end)
  catch
    :exit, _ -> nil
  end

  def source(
        {:vxpipe_webrtc_source, receiver, epoch, received_at,
         {:ex_webrtc, peer, {:rtp, track_id, _rid, %Packet{} = packet}}},
        %{source_receiver: receiver, source_epoch: current, peer_connection: peer} = state
      )
      when is_integer(received_at) do
    if held?(state) or current != epoch do
      # Admission gates affect forwarding, never receipt on the same transport.
      observe_arrival(state, track_id, packet, received_at)
      {:noreply, state}
    else
      forward(track_id, packet, received_at, epoch, state)
    end
  end

  def source(_message, state), do: {:noreply, state}

  def peer(
        {:ex_webrtc, _peer, {:rtp, _track, _rid, _packet}},
        %{source_receiver: receiver} = state
      )
      when is_pid(receiver),
      do: {:noreply, state}

  def peer(
        {:ex_webrtc, peer, {:rtp, track, _rid, %Packet{} = packet}},
        %{peer_connection: peer, handoff_gate: %{held?: true}} = state
      ) do
    observe_arrival(state, track, packet, System.monotonic_time(:millisecond))
    {:noreply, state}
  end

  def peer(
        {:ex_webrtc, peer, {:rtp, track_id, _rid, %Packet{} = packet}},
        %{peer_connection: peer} = state
      ),
      do: forward(track_id, packet, System.monotonic_time(:millisecond), nil, state)

  def peer(_message, state), do: {:noreply, state}

  def track_codecs(peer_connection, track_id) do
    peer_connection
    |> PeerConnection.get_transceivers()
    |> Enum.find(fn transceiver -> transceiver.receiver.track.id == track_id end)
    |> case do
      nil -> %{}
      transceiver -> Map.new(transceiver.codecs, &{&1.payload_type, &1})
    end
  end

  defp held?(state) do
    match?(%{held?: true}, Map.get(state, :handoff_gate)) or
      match?(%{held?: true}, Map.get(state, :source_gate))
  end

  defp observe_arrival(state, track_id, packet, received_at) do
    codec = state.audio_tracks |> Map.get(track_id, %{}) |> Map.get(packet.payload_type)

    if codec && OpusInput.supported?(codec) && byte_size(packet.payload) > 0 do
      Observer.packet(
        Map.get(state, :quality),
        packet.ssrc,
        packet.sequence_number,
        packet.timestamp,
        received_at * 1000
      )
    end

    codec
  end

  defp forward(track_id, packet, received_at, epoch, state) do
    state = ensure_track_codecs(track_id, state)
    codec = observe_arrival(state, track_id, packet, received_at)

    case IncomingAudio.forward_connection(codec, track_id, packet, state,
           received_at: received_at,
           source_epoch: epoch
         ) do
      {result, state} when result in [:ok, :drop] -> {:noreply, state}
      {:unavailable, state} -> {:stop, :shutdown, state}
    end
  end

  defp ensure_track_codecs(track_id, state) do
    if Map.has_key?(state.audio_tracks, track_id) do
      state
    else
      %{
        state
        | audio_tracks:
            Map.put(state.audio_tracks, track_id, track_codecs(state.peer_connection, track_id))
      }
    end
  end
end
