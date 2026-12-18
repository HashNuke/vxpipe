defmodule Vxpipe.Gateway.Probe.Peer do
  @moduledoc "In-process WebRTC endpoint for a private diagnostic session. PCM is mono 16 kHz signed little endian."
  use GenServer, restart: :temporary

  alias ExWebRTC.{PeerConnection, MediaStreamTrack}
  alias Vxpipe.Gateway.Probe.PeerTree
  alias Vxpipe.Gateway.WebRTC.{ConnectionSupervisor, OpusDecoder, OpusEncoder}

  @frame 640

  def open(session, role \\ :caller) when role in [:caller, :staff] do
    with {:ok, tree} <-
           DynamicSupervisor.start_child(
             Vxpipe.Gateway.Probe.Supervisor,
             {PeerTree, {self(), session, role}}
           ) do
      {:ok, PeerTree.child(tree, __MODULE__)}
    end
  catch
    :exit, _ -> {:error, :peer_unavailable}
  end

  def start_link(args), do: GenServer.start_link(__MODULE__, args)
  def play(pid, pcm), do: request(pid, {:play, pcm})
  def interrupt(pid), do: request(pid, :interrupt)
  def accept(pid), do: request(pid, :accept)
  def close(pid), do: request(pid, :close)

  defp request(pid, command) do
    GenServer.call(pid, command, 5000)
  catch
    :exit, {:noproc, _} when command == :close -> :ok
    :exit, _ -> {:error, :peer_unavailable}
  end

  @impl true
  def init({tree, owner, session, role}) do
    ref = Process.monitor(owner)
    Process.send_after(self(), :expire, 180_000)

    {:ok,
     %{
       owner: owner,
       monitor: ref,
       ready: false,
       role: role,
       attempt: nil,
       acceptance: :waiting,
       turn: nil,
       pending: <<>>,
       sequence: 0,
       timestamp: 0
     }, {:continue, {tree, session}}}
  end

  @impl true
  def handle_continue({tree, session}, state) do
    pc = PeerTree.child(tree, PeerConnection)
    track = MediaStreamTrack.new(:audio)
    label = if state.role == :staff, do: "vxpipe", else: "chat"

    with :ok <- PeerConnection.controlling_process(pc, self()),
         {:ok, channel} <- PeerConnection.create_data_channel(pc, label, ordered: true),
         {:ok, _} <- PeerConnection.add_transceiver(pc, track, direction: :sendrecv),
         {:ok, offer} <- PeerConnection.create_offer(pc),
         :ok <- PeerConnection.set_local_description(pc, offer),
         {:ok, id, answer} <-
           ConnectionSupervisor.accept_offer(session, offer, probe_owner: self()),
         :ok <- PeerConnection.set_remote_description(pc, answer),
         {:ok, encoder} <- OpusEncoder.new(sample_rate: 16_000),
         {:ok, decoder} <- OpusDecoder.new(16_000) do
      {:noreply,
       Map.merge(state, %{
         pc: pc,
         track: track.id,
         connection: id,
         channel: channel.ref,
         encoder: encoder,
         decoder: decoder
       })}
    else
      _ -> {:stop, :normal, state}
    end
  end

  @impl true
  def handle_call(_, {pid, _}, %{owner: owner} = state) when pid != owner,
    do: {:reply, {:error, :forbidden}, state}

  def handle_call(:close, _, state), do: {:stop, :normal, :ok, state}

  def handle_call(:accept, _, %{role: :staff, acceptance: :ready} = state) do
    message = %{id: "staff-accept", type: "transfer.accept", data: %{attempt_id: state.attempt}}
    :ok = PeerConnection.send_data(state.pc, state.channel, JSON.encode!(message))
    {:reply, :ok, %{state | acceptance: :sent}}
  end

  def handle_call(:accept, _, state), do: {:reply, {:error, :not_ready}, state}

  def handle_call(:interrupt, _, state) do
    if state.turn, do: notify(state, :interrupted)
    {:reply, :ok, %{state | turn: nil, pending: <<>>}}
  end

  def handle_call({:play, pcm}, _, state)
      when is_binary(pcm) and byte_size(pcm) in 2..960_000 and rem(byte_size(pcm), 2) == 0 do
    if available?(state.ready, is_nil(state.turn)) do
      turn = make_ref()
      {:reply, :ok, %{state | turn: turn, pending: pcm}}
    else
      {:reply, {:error, :busy}, state}
    end
  end

  def handle_call({:play, _}, _, state), do: {:reply, {:error, :invalid_audio}, state}

  @doc false
  def available?(ready, idle), do: ready and idle

  @impl true
  def handle_info({:DOWN, ref, :process, _, _}, %{monitor: ref} = state),
    do: {:stop, :normal, state}

  def handle_info(:expire, state), do: {:stop, :normal, state}
  def handle_info({:ex_webrtc, pc, event}, %{pc: pc} = state), do: event(event, state)

  def handle_info({:tick, deadline}, %{ready: true} = state) do
    state =
      if state.turn && state.pending == <<>> do
        notify(state, :sent)
        %{state | turn: nil}
      else
        state
      end

    {frame, rest} = frame(state.pending)

    with {:ok, payload} <- OpusEncoder.encode(state.encoder, frame) do
      packet =
        ExRTP.Packet.new(payload,
          payload_type: 111,
          sequence_number: state.sequence,
          timestamp: state.timestamp,
          ssrc: 1
        )

      :ok = PeerConnection.send_rtp(state.pc, state.track, packet)
      next = max(deadline + 20, System.monotonic_time(:millisecond) + 1)
      Process.send_after(self(), {:tick, next}, next, abs: true)

      {:noreply,
       %{
         state
         | sequence: rem(state.sequence + 1, 65536),
           timestamp: state.timestamp + 960,
           pending: rest
       }}
    else
      _ -> {:stop, :normal, state}
    end
  end

  def handle_info(_, state), do: {:noreply, state}

  defp frame(<<pcm::binary-size(@frame), rest::binary>>), do: {pcm, rest}
  defp frame(pcm), do: {pcm <> :binary.copy(<<0>>, @frame - byte_size(pcm)), <<>>}

  defp event({:ice_candidate, candidate}, state) do
    case ConnectionSupervisor.add_ice_candidates(state.connection, [candidate]) do
      :ok -> {:noreply, state}
      _ -> {:stop, :normal, state}
    end
  end

  defp event({:data_channel_state_change, ref, :open}, %{channel: ref, role: :caller} = state) do
    ready = %{
      id: "setup-ready",
      label: "rtvi-ai",
      type: "client-ready",
      data: %{version: "2.1.0"}
    }

    PeerConnection.send_data(state.pc, ref, JSON.encode!(ready))
    {:noreply, state}
  end

  defp event({:data, ref, payload}, %{channel: ref} = state) when byte_size(payload) <= 8192 do
    case JSON.decode(payload) do
      {:ok, message} -> sideband(message, state)
      _ -> {:noreply, state}
    end
  end

  defp event({:connection_state_change, status}, state)
       when status in [:failed, :closed, :disconnected], do: {:stop, :normal, state}

  defp event({:rtp, _, _, packet}, state) do
    case OpusDecoder.decode(state.decoder, packet.payload) do
      {:ok, pcm} -> notify(state, {:pcm, pcm})
      _ -> :ok
    end

    {:noreply, state}
  end

  defp event(_, state), do: {:noreply, state}

  defp sideband(
         %{"id" => "setup-ready", "type" => "bot-ready", "label" => "rtvi-ai"},
         %{role: :caller, ready: false} = state
       ) do
    send(self(), {:tick, System.monotonic_time(:millisecond)})
    notify(state, :ready)
    {:noreply, %{state | ready: true}}
  end

  defp sideband(
         %{
           "type" => "server-message",
           "label" => "rtvi-ai",
           "data" => %{"t" => "vxpipe.transfer", "v" => 1, "d" => %{"phase" => phase}}
         },
         %{role: :caller} = state
       )
       when phase in ["preparing", "completed", "failed", "recovering", "recovered"] do
    notify(state, {:transfer, phase})
    {:noreply, state}
  end

  defp sideband(
         %{"type" => "transfer.preparation", "data" => %{"attempt_id" => id}},
         %{role: :staff, attempt: nil} = state
       )
       when is_binary(id) do
    notify(state, :briefing)
    {:noreply, %{state | attempt: id}}
  end

  defp sideband(
         %{"type" => "transfer.acceptance_ready", "data" => %{"attempt_id" => id}},
         %{role: :staff, attempt: attempt} = state
       )
       when is_binary(id) do
    if arm?(attempt == id, state.acceptance == :waiting) do
      notify(state, :acceptance_ready)
      {:noreply, %{state | acceptance: :ready}}
    else
      {:noreply, state}
    end
  end

  defp sideband(
         %{"type" => "transfer.active", "data" => %{"attempt_id" => id}},
         %{role: :staff, attempt: id, acceptance: :sent} = state
       ) do
    send(self(), {:tick, System.monotonic_time(:millisecond)})
    notify(state, :active)
    {:noreply, %{state | ready: true, acceptance: :active}}
  end

  defp sideband(
         %{"id" => "staff-accept", "type" => "error"},
         %{role: :staff, acceptance: :sent} = state
       ) do
    notify(state, :acceptance_rejected)
    {:noreply, %{state | acceptance: :rejected}}
  end

  defp sideband(_, state), do: {:noreply, state}

  defp notify(state, message), do: send(state.owner, {:probe_peer, self(), message})

  @impl true
  def format_status(status),
    do: Map.merge(status, %{state: :redacted, message: :redacted, reason: :redacted, log: []})

  @doc false
  def arm?(same, waiting), do: same and waiting
end
