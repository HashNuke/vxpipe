defmodule Vxpipe.Gateway.Telephony.SIP.Owner do
  @moduledoc "Owns a single Sipper dialog and its UDP sockets through terminal cleanup."
  use GenServer, restart: :temporary

  alias Vxpipe.CallEngine.Telephony.{Event, Submission}
  alias Vxpipe.Gateway.AudioQuality.Observer
  alias Vxpipe.Gateway.Telephony.{Leg, OutgoingLeg, SourceEpoch, TransportReadiness}

  alias Vxpipe.Gateway.Telephony.SIP.{
    G722,
    Incoming,
    Jitter,
    Ports,
    ProbeAudio,
    Registration,
    RTCP,
    RTP,
    SDP,
    SecureMedia
  }

  def start_link(args), do: GenServer.start_link(__MODULE__, args)

  def submission({:ok, pid}) do
    submission_for(pid, GenServer.call(pid, :attempt, 1000))
  catch
    :exit, _ -> {:error, :sip_admission_failed}
  end

  def submission({:error, _}), do: {:error, :sip_admission_failed}

  defp submission_for(pid, attempt) do
    {:ok,
     %Submission{
       status: :accepted,
       owner: pid,
       remote_attempt_id: attempt,
       provider_call_control_id: nil
     }}
  end

  @impl true
  def init({config, dial}) do
    Process.flag(:sensitive, true)

    case Ports.reserve(config.media_ip, config.media_ports) do
      {:ok, ports} ->
        attempt = Base.url_encode64(:crypto.strong_rand_bytes(18), padding: false)

        timeout =
          if is_struct(dial, Incoming),
            do: max(0, dial.deadline - System.monotonic_time(:millisecond)),
            else: 5000

        Process.send_after(self(), :attach_deadline, timeout)

        {:ok,
         %{
           attempt: attempt,
           config: config,
           ports: ports,
           dial: dial,
           direction: if(is_struct(dial, Incoming), do: :incoming, else: :outgoing),
           handle: if(is_struct(dial, Incoming), do: dial.invitation),
           claimed: false,
           binding: nil,
           account_monitor: Sipper.monitor(config.account),
           leg_monitor: nil,
           offered: [],
           codec_port: nil,
           answers: %{},
           rtp: nil,
           key: if(Map.get(config, :media) == :srtp, do: SecureMedia.key()),
           crypto: nil,
           media_request: nil,
           queue: %{},
           queue_limit: 8,
           entry: nil,
           source_gate: SourceEpoch.new(),
           source_epoch: make_ref(),
           briefing: nil,
           stats: RTCP.new(),
           quality: nil,
           stream_id: nil,
           readiness_resource: nil,
           ending: false
         }}

      {:error, reason} ->
        {:stop, reason}
    end
  end

  @impl true
  def handle_call(:attempt, _, state), do: {:reply, state.attempt, state}

  def handle_call(:decline, _, %{direction: :incoming, binding: nil} = state) do
    result =
      case Sipper.decline(state.handle, :declined) do
        :ok -> submission_for(self(), state.attempt)
        _ -> {:error, :unknown_sip_invitation}
      end

    {:stop, :normal, result, state}
  end

  def handle_call(:decline, _, state), do: {:reply, {:error, :already_attached}, state}

  def handle_call(:claim, _, %{direction: :incoming, claimed: false, ending: false} = state),
    do: {:reply, submission_for(self(), state.attempt), %{state | claimed: true}}

  def handle_call(:claim, _, state), do: {:reply, {:error, :unknown_sip_invitation}, state}

  @impl true
  def handle_info({:sipper_invitation, i, :assigned}, %{handle: i} = state) do
    case Incoming.admit(state.config, state.dial, state.attempt) do
      {:ok, _} -> {:noreply, state}
      _ -> decline(state)
    end
  end

  def handle_info({:admission_failed, attempt}, %{attempt: attempt, binding: nil} = state),
    do: decline(state)

  def handle_info({:sipper_invitation, i, :connected}, %{handle: i, ending: false} = state),
    do: connect(state, state.dial.peer)

  def handle_info({:sipper_invitation, i, event}, %{handle: i} = state), do: signal(event, state)

  def handle_info(
        {:telephony_attached, direction, %{remote_attempt_id: id} = binding},
        %{binding: nil, attempt: id, direction: direction, ending: false} = state
      ) do
    state = %{
      state
      | binding: binding,
        entry: Map.get(binding, :entry_attempt),
        leg_monitor: Process.monitor(binding.leg),
        readiness_resource: TransportReadiness.new(binding)
    }

    submit(state)
  end

  def handle_info(:end_deadline, %{ending: true} = state), do: {:stop, :normal, state}

  def handle_info(:attach_deadline, %{binding: nil} = state), do: {:stop, :normal, state}

  def handle_info({:sipper_call, handle, event}, %{handle: handle} = state),
    do: signal(event, state)

  def handle_info({:telephony_end, leg, id, _}, %{binding: %{leg: current}} = state) do
    if authorized_end?(current, state.attempt, leg, id),
      do: hangup(state),
      else: {:noreply, state}
  end

  def handle_info({:DOWN, ref, :process, _, _}, %{account_monitor: ref} = state),
    do: {:stop, :normal, state}

  def handle_info({:DOWN, ref, :process, _, _}, %{leg_monitor: ref} = state),
    do: hangup(state)

  def handle_info({:vxpipe_sts_source_hold, scope}, state) do
    case SourceEpoch.hold(state.source_epoch, state.source_gate, scope) do
      {:ok, receipt, epoch, gate} ->
        SourceEpoch.reply(scope, :vxpipe_sts_source_hold_ack, {:ok, receipt})
        {:noreply, %{state | source_epoch: epoch, source_gate: gate}}

      {:error, reason} ->
        SourceEpoch.reply(scope, :vxpipe_sts_source_hold_ack, {:error, reason})
        {:noreply, state}
    end
  end

  def handle_info({:vxpipe_sts_source_arm, scope}, state) do
    case SourceEpoch.arm(state.source_epoch, state.source_gate, scope) do
      {:ok, epoch, gate} ->
        SourceEpoch.reply(scope, :vxpipe_sts_source_arm_ack, {:ok, epoch})
        {:noreply, %{state | source_epoch: epoch, source_gate: gate}}

      {:error, reason} ->
        SourceEpoch.reply(scope, :vxpipe_sts_source_arm_ack, {:error, reason})
        {:noreply, state}
    end
  end

  def handle_info({:vxpipe_phone_readiness, receiver, ref}, state) do
    TransportReadiness.reply(state, receiver, ref)
    {:noreply, state}
  end

  def handle_info({:sip_entry_ready, attempt, at}, %{entry: attempt, ending: false} = state)
      when is_reference(attempt) and is_integer(at) do
    queue = Jitter.release(state.queue)
    {:noreply, %{state | entry: at, queue: queue, queue_limit: Jitter.pickup_limit(queue)}}
  end

  def handle_info({:udp, socket, ip, port, raw}, %{ports: %{rtp: socket}, rtp: rtp} = state)
      when not is_nil(rtp) do
    :inet.setopts(socket, active: :once)

    with true <- ip == rtp.peer.ip and port == rtp.peer.port,
         {:ok, plain} <- SecureMedia.unprotect(state.crypto, :rtp, raw) do
      RTP.observe(state.quality, rtp, plain)

      {:noreply,
       %{
         state
         | queue:
             Jitter.enqueue(
               rtp,
               state.queue,
               {ip, port},
               plain,
               state.source_epoch,
               if(is_reference(state.entry), do: :pending, else: state.queue_limit)
             )
       }}
    else
      _ -> {:noreply, state}
    end
  end

  def handle_info({:playout, deadline}, %{rtp: rtp, queue: queue} = state)
      when not is_nil(rtp) and map_size(queue) > 0 and not is_reference(state.entry) do
    {{source, raw, arrival, epoch}, queue} = Jitter.pop(queue, rtp.sequence, deadline)
    state = %{state | queue: queue, queue_limit: Jitter.after_pop(state.queue_limit, queue)}
    result = RTP.receive_packet(rtp, source, raw)

    next =
      case result do
        {:audio, packet, next} ->
          _ =
            ProbeAudio.received(
              state.binding,
              state.source_gate,
              state.source_epoch,
              epoch,
              packet,
              next
            )

          forward_audio(%{state | rtp: next}, %{
            packet
            | source_epoch: epoch,
              received_at: admitted_at(arrival, state.entry)
          })

        {:digit, digit, next} ->
          receipt =
            case state.briefing do
              {mark, at} when arrival >= at -> mark
              _ -> nil
            end

          # RTP suppresses repeated end packets and extends the sequence across wrap.
          dispatch(state, :dtmf,
            digit: digit,
            provider_event_id: "#{state.stream_id}:#{next.sequence}",
            briefing_receipt: receipt
          )

          %{state | rtp: next}

        {:drop, next} ->
          %{state | rtp: next}
      end

    if next.ending,
      do: {:noreply, next},
      else: {:noreply, %{next | stats: RTCP.observe(state.stats, next.rtp, arrival)}}
  end

  def handle_info({:udp, socket, ip, port, raw}, %{ports: %{rtcp: socket}, rtp: rtp} = state)
      when not is_nil(rtp) do
    :inet.setopts(socket, active: :once)

    with true <-
           ip == rtp.peer.ip and port == rtp.peer.port + 1 and
             port in state.config.remote_media_ports,
         {:ok, plain} <- SecureMedia.unprotect(state.crypto, :rtcp, raw) do
      {:noreply,
       %{state | stats: RTCP.receive_report(state.stats, rtp.source, plain, state.quality)}}
    else
      _ -> {:noreply, state}
    end
  end

  def handle_info(:report, %{rtp: rtp} = state) when not is_nil(rtp) do
    Process.send_after(self(), :report, 2500 + :rand.uniform(5000))
    {:noreply, report(state, false)}
  end

  def handle_info({:sip_audio, id, <<_::1280>> = audio}, %{stream_id: id, rtp: rtp} = state)
      when not is_nil(rtp) do
    handle_info({:sip_audio, id, audio, nil}, state)
  end

  def handle_info(
        {:sip_audio, id, <<_::1280>> = audio, token},
        %{stream_id: id, rtp: rtp} = state
      )
      when not is_nil(rtp) do
    if rtp.codec == :pcmu, do: transmit(state, audio, token), else: hangup(state)
  end

  def handle_info(
        {:sip_pcm, id, <<_::5120>> = pcm, token},
        %{stream_id: id, rtp: %{codec: :g722}} = state
      ) do
    case G722.encode(state.codec_port, pcm) do
      {:ok, audio} -> transmit(state, audio, token)
      _ -> hangup(state)
    end
  end

  def handle_info({port, {:exit_status, _}}, %{codec_port: port} = state) when is_port(port),
    do: hangup(state)

  def handle_info({:vxpipe_playback_command, id, action, receiver, ref}, %{stream_id: id} = state)
      when action in [:clear, :drain, :briefing_drain] and not state.ending do
    send(receiver, {:vxpipe_playback_ack, ref, :ok})

    state =
      if action == :briefing_drain,
        do: %{state | briefing: {ref, System.monotonic_time(:microsecond)}},
        else: state

    {:noreply, state}
  end

  def handle_info({:vxpipe_playback_command, _id, _action, receiver, ref}, state) do
    send(receiver, {:vxpipe_playback_ack, ref, {:error, :stream_unavailable}})
    {:noreply, state}
  end

  def handle_info(message, %{media_request: request} = state) when not is_nil(request) do
    case :gen_server.check_response(message, request) do
      :no_reply -> {:noreply, state}
      _ -> {:noreply, %{state | media_request: nil}}
    end
  end

  def handle_info(_, state), do: {:noreply, state}

  @impl true
  def format_status(status), do: Map.new(status, fn {key, _} -> {key, :redacted} end)

  # Only post-answer packets can enter the queue. Their earliest delivery
  # time is the single activation of this exact phone, never a later policy.
  defp admitted_at(arrival, entry) do
    at = System.convert_time_unit(arrival, :microsecond, :millisecond)

    if is_integer(entry),
      do: max(at, System.convert_time_unit(entry, :microsecond, :millisecond)),
      else: at
  end

  defp transmit(%{rtp: rtp} = state, audio, token) do
    {raw, next} = RTP.encode(rtp, audio)

    with {:ok, wire} <- SecureMedia.protect(state.crypto, :rtp, raw),
         :ok <- :gen_udp.send(state.ports.rtp, rtp.peer.ip, rtp.peer.port, wire) do
      _ = ProbeAudio.sent(state.binding, token, raw, :ok, rtp.tx.packets == 0)
      {:noreply, %{state | rtp: next}}
    else
      _ -> hangup(state)
    end
  end

  defp decline(state) do
    Sipper.decline(state.handle, :declined)
    {:stop, :normal, state}
  end

  defp submit(%{direction: :incoming, claimed: true} = state) do
    answer =
      SDP.description(
        Map.get(state.config, :advertised_media_ip, state.config.media_ip),
        state.ports.port,
        state.dial.peer.dtmf,
        state.key,
        Map.get(state.dial.peer, :tag, 1),
        [state.dial.peer.codec],
        Map.get(state.dial.peer, :digits)
      )

    case Sipper.accept(state.handle, answer) do
      :ok -> {:noreply, state}
      _ -> finish(state, :failed)
    end
  end

  defp submit(%{direction: :outgoing} = state) do
    case Registration.target(state.config, state.dial.to) do
      :error -> finish(state, :failed)
      target -> submit_outgoing(state, target)
    end
  end

  defp submit_outgoing(state, target) do
    config = state.config

    codecs = G722.capabilities(config)

    offer =
      SDP.description(
        Map.get(config, :advertised_media_ip, config.media_ip),
        state.ports.port,
        101,
        state.key,
        1,
        codecs
      )

    attempt = Sipper.prepare_call(config.account)

    auth = if Map.get(config, :transport) == :tls, do: :account, else: :none

    case Sipper.submit_call(attempt, target, [auth: auth, offer: offer], 2500) do
      {:ok, call} ->
        {:noreply, %{state | handle: call, offered: codecs}}

      {:error, %{kind: :admission_unknown}} ->
        Sipper.withdraw(attempt)
        {:stop, :normal, state}

      {:error, _} ->
        finish(state, :failed)
    end
  end

  defp signal({:offer, _, exchange, _, _, _}, %{direction: :outgoing} = state) do
    Sipper.reject(state.handle, exchange, :unacceptable)
    {:noreply, state}
  end

  defp signal({:answer, leg, _, _, {"application/sdp", body}}, state) do
    config = state.config

    result =
      SDP.negotiate(
        body,
        config.remote_media_ips,
        config.remote_media_ports,
        Map.get(config, :media, :loopback),
        :answer,
        state.offered
      )

    {:noreply, put_in(state.answers[leg], result)}
  end

  defp signal({:connected, leg}, %{ending: false} = state) do
    case Map.fetch(state.answers, leg) do
      {:ok, {:ok, %{tag: tag}}} when tag != 1 ->
        hangup(state)

      {:ok, {:ok, peer}} ->
        connect(state, peer)

      _ ->
        hangup(state)
    end
  end

  defp signal({:ended, _, :unconfirmed}, state), do: {:stop, :normal, state}
  defp signal({:ending, _}, state), do: {:noreply, release(state)}

  defp signal({:ended, _, {status, _}}, state) when status in [:unconfirmed, :failed],
    do: {:stop, :normal, state}

  defp signal({:ended, reason, _}, state), do: finish(state, end_reason(reason))
  defp signal(_, state), do: {:noreply, state}

  @doc false
  def prime?(direction, connected), do: direction == :outgoing and not connected

  defp connect(state, peer) do
    prime = prime?(state.direction, not is_nil(state.rtp))

    with {:ok, codec_port} <- G722.start_stream(peer.codec, state.attempt),
         {:ok, crypto} <- SecureMedia.open(state.key, Map.get(peer, :key)),
         state = %{
           state
           | crypto: crypto,
             codec_port: codec_port,
             key: nil,
             rtp: RTP.new(Map.delete(peer, :key)),
             stream_id: state.attempt,
             answers: %{}
         },
         :ok <- Ports.discard_early(state.ports),
         :ok <- dispatch(state, :answered, []),
         :ok <- dispatch(state, :media_started, []),
         :ok <- :inet.setopts(state.ports.rtp, active: :once),
         :ok <- :inet.setopts(state.ports.rtcp, active: :once) do
      Process.send_after(self(), :report, 1250 + :rand.uniform(2500))
      Observer.finish(state.quality)

      quality =
        Observer.start(
          state.binding,
          state.binding.client_state_leg_id,
          {:sip, peer.codec},
          :network,
          sender: state.rtp.tx.ssrc
        )

      state = %{state | quality: quality}

      if prime,
        do: send_silence(state),
        else: {:noreply, state}
    else
      _ -> hangup(state)
    end
  end

  # Symmetric peers can withhold the greeting until they learn the RTP source.
  # Use only synthetic silence, never caller audio from before the handoff.
  defp send_silence(%{rtp: %{codec: :pcmu}} = state),
    do: transmit(state, :binary.copy(<<255>>, 160), nil)

  defp send_silence(%{rtp: %{codec: :g722}} = state) do
    case G722.encode(state.codec_port, <<0::5120>>) do
      {:ok, audio} -> transmit(state, audio, nil)
      _ -> hangup(state)
    end
  end

  defp end_reason(reason) when reason in [:local, :remote], do: :hangup
  defp end_reason({:failed, %{status: 486}}), do: :busy
  defp end_reason({:failed, %{status: 603}}), do: :rejected

  defp end_reason({:failed, %{status: status}}) when status in [404, 408, 480, 502, 503, 504],
    do: :connection_failed

  defp end_reason(:ring_timeout), do: :no_answer
  defp end_reason(_), do: :failed

  @doc false
  def authorized_end?(leg, attempt, leg, attempt), do: true
  def authorized_end?(_, _, _, _), do: false

  defp hangup(%{ending: true} = state), do: {:noreply, state}

  defp hangup(state) do
    Sipper.hangup(state.handle)
    {:noreply, release(state)}
  end

  defp report(%{rtp: nil} = state, _), do: state

  defp report(state, final?) do
    peer = state.rtp.peer

    if (peer.port + 1) in state.config.remote_media_ports do
      {raw, stats} = RTCP.report(state.stats, state.rtp, final?)

      with {:ok, wire} <- SecureMedia.protect(state.crypto, :rtcp, raw) do
        :gen_udp.send(state.ports.rtcp, peer.ip, peer.port + 1, wire)
      end

      %{state | stats: stats}
    else
      state
    end
  end

  defp release(%{ending: true} = state), do: state

  defp release(state) do
    Process.send_after(self(), :end_deadline, 5000)
    Observer.finish(state.quality)
    report(state, true)
    Ports.close(state.ports)
    %{state | rtp: nil, ending: true}
  end

  defp finish(%{binding: nil} = state, _), do: {:stop, :normal, state}

  defp finish(state, reason) do
    Observer.finish(state.quality)

    fields =
      case reason do
        :rejected -> [end_reason: :failed, callee_declined?: true]
        :connection_failed -> [end_reason: :failed, connection_failed?: true]
        _ -> [end_reason: reason]
      end

    dispatch(state, :ended, fields)
    {:stop, :normal, state}
  end

  # Keep the owner as the authenticated sender. Only one frame may wait
  # on the leg, so backpressure cannot block playout or queue stale speech.
  defp forward_audio(%{rtp: %{codec: :g722}} = state, %{codec: :pcmu} = packet) do
    {:ok, narrow} = Vxpipe.Providers.Twilio.PCMU.Codec.decode(packet.payload)

    {pcm, _} =
      Vxpipe.CallEngine.Media.PCMResampler.resample(narrow, packet.timestamp * 8, 8000, 16000)

    forward_audio(state, %{packet | codec: :linear16, sample_rate: 16000, payload: pcm})
  end

  defp forward_audio(state, %{codec: :g722} = packet) do
    case G722.decode(state.codec_port, packet.payload) do
      {:ok, pcm} ->
        forward_audio(state, %{packet | codec: :linear16, payload: pcm})

      {:error, _} ->
        {:noreply, ending} = hangup(state)
        ending
    end
  end

  defp forward_audio(%{media_request: nil} = state, packet) do
    frame = event(state, :media, media: packet, sequence_number: packet.sequence_number)
    request = :gen_server.send_request(state.binding.leg, {:event, frame})
    %{state | media_request: request}
  end

  defp forward_audio(state, _packet), do: state

  defp dispatch(state, kind, fields) do
    module = if state.direction == :incoming, do: Leg, else: OutgoingLeg
    module.dispatch(state.binding.leg, event(state, kind, fields), 2000)
  end

  defp event(state, kind, fields) do
    binding = state.binding

    event = %Event{
      kind: kind,
      provider: binding.provider,
      connection_type: "sip",
      remote_attempt_id: state.attempt,
      provider_call_control_id: nil,
      provider_connection_id: binding.provider_connection_id,
      leg_id: binding.client_state_leg_id,
      stream_id: state.stream_id,
      occurred_at: DateTime.utc_now(),
      occurred_at_provenance: :locally_measured
    }

    struct!(event, fields)
  end
end
