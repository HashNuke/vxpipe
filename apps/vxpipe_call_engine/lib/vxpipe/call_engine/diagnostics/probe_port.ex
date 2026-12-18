defmodule Vxpipe.CallEngine.Diagnostics.ProbePort do
  @moduledoc "Bounded producer for exact speech and WebRTC observations. No media waits on a probe."
  alias Vxpipe.CallEngine.Diagnostics.ProbePolicy

  @stride 4_294_967_296
  @max_pending 64
  @max_bytes 262_144
  @input [:held_input, :caller_rtp, :normalized_input, :stt_accepted, :native_accepted]
  @output [:provider_reply, :converted_reply, :egress_pcm, :egress_rtp]
  @stages (@input -- [:held_input]) ++ @output
  @indices @stages |> Enum.with_index(5) |> Map.new()
  @derive {Inspect, only: []}
  defstruct [:receiver, :token, :binding, :stats, :gate, :owner, :authority, :expires, :scope]

  def new(grant, token, authority, gate) do
    binding = :ets.new(:probe_connection, [:set, :public, read_concurrency: true])

    if id = Map.get(grant, :connection_id),
      do: :ets.insert_new(binding, {:connection, id, :sip, 0})

    %__MODULE__{
      receiver: self(),
      token: token,
      gate: gate,
      authority: authority,
      owner: grant.owner,
      expires: System.monotonic_time(:millisecond) + grant.ttl_ms,
      scope:
        Map.take(grant, [
          :tenant_key,
          :room_id,
          :incarnation_id,
          :participant_id,
          :connection_id,
          :recording
        ]),
      binding: binding,
      stats: :atomics.new(4 + 2 * length(@stages), signed: false)
    }
  end

  def bind(port, session, id, epoch) do
    if same_room?(port.scope, session) and session.participant_id == port.scope.participant_id and
         is_binary(id) and byte_size(id) in 1..128 and is_reference(epoch) and
         :ets.insert_new(port.binding, {:connection, id, epoch, 0}), do: :ok, else: :ignored
  end

  # The room owns cutover decisions. Even the first SIP packet must wait
  # for the room to reopen its inputs after a hold or overlapping transfer.
  def hold_source(port, room, id, token) when is_reference(token) do
    with true <- same_room?(port.scope, room),
         [{:connection, ^id, _, version}] <- :ets.lookup(port.binding, :connection) do
      :ets.insert(port.binding, {:connection, id, {:held, token}, version})
      :ok
    else
      _ -> :ignored
    end
  end

  def commit_source(port, room, id, token, next)
      when is_reference(token) and is_reference(next) do
    with true <- same_room?(port.scope, room),
         [{:connection, ^id, {:held, ^token} = held, version}] when version < 65535 <-
           :ets.lookup(port.binding, :connection),
         1 <- rotate(port.binding, id, held, next, version, version + 1) do
      :ok
    else
      _ -> :ignored
    end
  end

  defp rotate(table, id, old, next, version, new_version) do
    :ets.select_replace(table, [
      {{:connection, id, old, version}, [], [{{:connection, id, next, new_version}}]}
    ])
  end

  def offer(port, stage, frame) do
    interval = ProbePolicy.interval(port.gate)

    with true <- interval > 0 and active?(port),
         true <- same_room?(port.scope, frame),
         [{:connection, connection, epoch, version}] <- :ets.lookup(port.binding, :connection),
         true <- connection == frame.connection_id,
         true <- supported?(frame),
         true <- allowed?(port, stage, frame, epoch, ProbePolicy.peer(port.gate, interval)) do
      if stage == :held_input do
        exclude(port, :native_accepted)
        :atomics.add(port.stats, 4, 1)
      else
        if stage == :caller_rtp and frame.codec == :g722 do
          :ets.insert(port.binding, {:wideband, true})
        end

        submit(port, stage, frame, {interval, version})
      end
    else
      _ -> exclude(port, stage)
    end
  end

  def active?(port) do
    Process.alive?(port.authority) and
      Process.alive?(port.owner) and System.monotonic_time(:millisecond) < port.expires
  end

  defp same_room?(scope, frame) do
    scope.tenant_key == frame.tenant_id and scope.room_id == frame.room_id and
      scope.incarnation_id == frame.incarnation_id
  end

  # Only the authenticated socket owner can introduce the initial SIP epoch.
  defp allowed?(port, :caller_rtp, %{codec: codec} = frame, :sip, _)
       when codec in [:pcmu, :g722] do
    port.scope.participant_id == frame.participant_id and is_reference(frame.source_epoch) and
      rotate(port.binding, frame.connection_id, :sip, frame.source_epoch, 0, 0) == 1
  end

  defp allowed?(port, stage, frame, epoch, _) when stage in @input do
    port.scope.participant_id == frame.participant_id and is_reference(epoch) and
      Map.get(frame, :source_epoch) == epoch
  end

  defp allowed?(_, stage, frame, _, peer) when stage in @output,
    do: output_allowed?(peer, frame.participant_id, frame.audio_scope, frame.origin)

  defp allowed?(_, _, _, _, _), do: false

  @doc false
  def output_allowed?(peer, peer, :conversation, :participant), do: true
  def output_allowed?(_, _, _, _), do: false

  # Only a single direct playback frame can be in flight. Its reference,
  # never its PCM, travels through the media pipeline to the UDP owner.
  def stage_sip(port, current, id, pcm) when byte_size(pcm) in [640, 1920] do
    interval = ProbePolicy.interval(port.gate)

    with true <- interval > 0 and active?(port) and same_room?(port.scope, current),
         %{connection_id: ^id} <- port.scope,
         peer = ProbePolicy.peer(port.gate, interval),
         true <-
           output_allowed?(
             peer,
             current.source_participant_id,
             current.audio_scope,
             current.origin
           ) do
      token = make_ref()
      version = :ets.lookup_element(port.binding, :connection, 4)

      if :ets.member(port.binding, :playout) do
        dropped(port, :egress_pcm)
        dropped(port, :egress_rtp)
      end

      samples = if port.scope.recording, do: :binary.copy(pcm)

      :ets.insert(
        port.binding,
        {:playout, token, {interval, version}, current.sample_rate, samples}
      )

      token
    else
      _ -> exclude_playout(port)
    end
  end

  def sent_sip(port, binding, token, packet) do
    with pt when pt in [0, 9] <- Map.get(packet, :payload_type, 0),
         true <- byte_size(packet.payload) == 160,
         true <- same_room?(port.scope, binding),
         true <- port.scope.participant_id == binding.participant_id,
         true <- port.scope.connection_id == binding.client_state_leg_id,
         [{:playout, ^token, {interval, _} = ticket, rate, samples} = slot] <-
           :ets.lookup(port.binding, :playout),
         true <- :ets.delete_object(port.binding, slot),
         true <- ProbePolicy.interval(port.gate) == interval and active?(port) do
      frame = %{
        channels: 1,
        stream_start: Map.get(packet, :stream_start, false),
        codec: if(pt == 9, do: :g722, else: :pcmu),
        sample_rate: if(pt == 9, do: 16000, else: 8000),
        payload: packet.payload,
        sequence_number: packet.sequence_number,
        timestamp: packet.timestamp
      }

      # On a metrics-only run samples is nil. The handoff sends only a counter.
      submit(
        port,
        :egress_pcm,
        %{frame | codec: :linear16, sample_rate: rate, payload: samples},
        ticket
      )

      submit(port, :egress_rtp, frame, ticket)
    else
      _ -> exclude_playout(port)
    end
  end

  defp supported?(%{codec: :g722, sample_rate: 16000, channels: 1, payload: <<_::1280>>}),
    do: true

  defp supported?(%{codec: :pcmu, sample_rate: 8000, channels: 1, payload: <<_::1280>>}), do: true

  defp supported?(%{codec: :linear16, sample_rate: rate, channels: 1, payload: payload} = frame),
    do:
      rate in [8000, 12000, 16000, 24000, 32000, 44100, 48000] and
        Map.get(frame, :byte_order, :little) == :little and is_binary(payload) and
        byte_size(payload) in 2..65536 and rem(byte_size(payload), 2) == 0

  defp supported?(%{codec: :opus, sample_rate: 48000, channels: channels, payload: payload}),
    do:
      channels in [1, 2] and is_binary(payload) and byte_size(payload) in 1..4096 and
        Vxpipe.CallEngine.Media.OpusSilence.duration_us(payload) in 2500..120_000

  defp supported?(_), do: false

  defp submit(port, stage, frame, interval) do
    bytes = if port.scope.recording, do: byte_size(frame.payload), else: 0

    if reserve(port.stats, bytes, 8) do
      deliver(port, stage, frame, bytes, interval)
    else
      dropped(port, stage)
    end
  end

  defp deliver(port, stage, frame, bytes, {interval, version} = ticket) do
    if ProbePolicy.interval(port.gate) == interval and
         :ets.lookup_element(port.binding, :connection, 4) == version and
         (stage not in @input or is_reference(:ets.lookup_element(port.binding, :connection, 3))) do
      window = if bytes > 0, do: packet(port, stage, frame, ticket)
      message = {:observation, port.token, stage, window, bytes}

      case :erlang.send(port.receiver, message, [:nosuspend, :noconnect]) do
        :ok ->
          :ok

        _ ->
          release(port, bytes)
          dropped(port, stage)
      end
    else
      release(port, bytes)
      exclude(port, stage)
    end
  end

  def connection_id(port) do
    case :ets.lookup(port.binding, :connection) do
      [{:connection, id, _epoch, _version}] -> id
      [] -> nil
    end
  end

  defp format(%{codec: :g722}), do: {"g722", 320}
  defp format(%{codec: :pcmu, payload: payload}), do: {"pcmu", byte_size(payload)}
  defp format(%{codec: :linear16, payload: payload}), do: {"s16le", div(byte_size(payload), 2)}

  defp format(%{codec: :opus, payload: payload}),
    do: {"opus", div(Vxpipe.CallEngine.Media.OpusSilence.duration_us(payload) * 48, 1000)}

  # WebRTC keeps original RTP coordinates at PCM observation boundaries.
  # Recognition and native speech receive timestamps scaled to their input rate.
  @doc false
  def timing(:webrtc, stage, _rate, timestamp) when stage in [:normalized_input, :egress_pcm],
    do: {48_000, timestamp}

  def timing(:sip, stage, _rate, timestamp) when stage in [:caller_rtp, :egress_rtp, :egress_pcm],
    do: {8_000, timestamp}

  # SIP speech starts with milliseconds, then conversion scales that value
  # by rate/8000. Recover milliseconds for rates with a fractional clock.
  def timing(:sip_wideband, stage, rate, timestamp)
      when stage in [:normalized_input, :stt_accepted, :native_accepted] and is_integer(timestamp) do
    if rem(rate, 16) == 0,
      do: {div(rate, 16), timestamp},
      else: {1000, div(timestamp * 16000, rate)}
  end

  def timing(:sip, stage, rate, timestamp)
      when stage in [:normalized_input, :stt_accepted, :native_accepted] and is_integer(timestamp) do
    if rem(rate, 8) == 0,
      do: {div(rate, 8), timestamp},
      else: {1_000, div(timestamp * 8_000, rate)}
  end

  def timing(_, _, rate, timestamp), do: {rate, timestamp}

  defp packet(port, stage, frame, {interval, version}) do
    {codec, samples} = format(frame)
    transport = if is_binary(Map.get(port.scope, :connection_id)), do: :sip, else: :webrtc

    transport =
      if transport == :sip and stage in [:normalized_input, :stt_accepted, :native_accepted] and
           :ets.member(port.binding, :wideband), do: :sip_wideband, else: transport

    {clock_rate, timestamp} =
      timing(transport, stage, frame.sample_rate, position(Map.get(frame, :timestamp)))

    %{
      epoch: ProbePolicy.epoch(port.gate, interval) * 65536 + version,
      at_us: System.monotonic_time(:microsecond),
      segment: excluded(port, stage) + observer_dropped(port, stage),
      rate: frame.sample_rate,
      clock_rate: clock_rate,
      channels: channels(frame),
      codec: codec,
      samples: samples,
      stream_start: Map.get(frame, :stream_start, false),
      filtered_tail: Map.get(frame, :filtered_tail, false),
      sequence: position(Map.get(frame, :sequence_number)),
      timestamp: timestamp,
      data: :binary.copy(frame.payload)
    }
  end

  defp channels(%{codec: :opus, payload: <<_::5, stereo::1, _::bitstring>>}), do: 1 + stereo
  defp channels(_), do: 1

  defp position(value) when value in 0..9_007_199_254_740_991, do: value
  defp position(_), do: nil

  defp reserve(_stats, _bytes, 0), do: false

  defp reserve(stats, bytes, attempts) do
    pending = :atomics.get(stats, 1)

    cond do
      not fits?(div(pending, @stride), rem(pending, @stride) + bytes) -> false
      :atomics.compare_exchange(stats, 1, pending, pending + @stride + bytes) == :ok -> true
      true -> reserve(stats, bytes, attempts - 1)
    end
  end

  @doc false
  def fits?(count, bytes), do: count < @max_pending and bytes <= @max_bytes

  def release(port, bytes), do: :atomics.sub(port.stats, 1, @stride + bytes)
  def held_input_frames(port), do: :atomics.get(port.stats, 4)
  def observer_dropped(port), do: :atomics.get(port.stats, 2)
  def excluded(port), do: :atomics.get(port.stats, 3)

  def observer_dropped(port, stage), do: :atomics.get(port.stats, Map.fetch!(@indices, stage))

  def excluded(port, stage),
    do: :atomics.get(port.stats, Map.fetch!(@indices, stage) + length(@stages))

  defp exclude_playout(port) do
    exclude(port, :egress_pcm)
    exclude(port, :egress_rtp)
  end

  defp exclude(port, :held_input), do: exclude(port, :native_accepted)

  defp exclude(port, stage) when stage in @stages do
    :atomics.add(port.stats, 3, 1)
    :atomics.add(port.stats, Map.fetch!(@indices, stage) + length(@stages), 1)
    :ignored
  end

  defp exclude(_, _), do: :ignored

  defp dropped(port, stage) do
    :atomics.add(port.stats, 2, 1)
    :atomics.add(port.stats, Map.fetch!(@indices, stage), 1)
    :ignored
  end
end
