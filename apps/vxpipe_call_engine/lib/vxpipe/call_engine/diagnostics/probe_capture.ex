defmodule Vxpipe.CallEngine.Diagnostics.ProbeCapture do
  @moduledoc """
  Ephemeral observations for one opted-in and authorized diagnostic run.
  The grant authority owns the opaque handle and rechecks access before reading.
  Ordinary media producers only do a local registration lookup.
  """
  use GenServer, restart: :temporary

  alias Vxpipe.CallEngine.Diagnostics.{
    ProbeEvidence,
    ProbePolicy,
    ProbePort,
    ProbeRegistry,
    ProbeSupervisor
  }

  alias Vxpipe.CallEngine.MediaPolicy.Authority

  @derive {Inspect, only: []}
  defstruct [:pid, :token, :incarnation_id]
  @unavailable {:error, :capture_unavailable}
  @retention_ms 300_000

  def open(
        %{incarnation_id: incarnation, owner: owner, ttl_ms: ttl, recording: recording} = grant
      )
      when is_binary(incarnation) and is_pid(owner) and node(owner) == node() and
             ttl in 1..180_000 and is_boolean(recording) do
    token = make_ref()

    with true <- Process.alive?(owner),
         {:ok, pid} <-
           DynamicSupervisor.start_child(ProbeSupervisor, {__MODULE__, {grant, token}}) do
      {:ok, %__MODULE__{pid: pid, token: token, incarnation_id: incarnation}}
    else
      _ -> @unavailable
    end
  catch
    :exit, _ -> @unavailable
  end

  def open(_), do: @unavailable

  def start_link(arg), do: GenServer.start_link(__MODULE__, arg)

  @doc "Bind the one authenticated web connection before accepting early media."
  def bind(session, id, epoch), do: with_port(session, &ProbePort.bind(&1, session, id, epoch))

  @doc "Fence caller capture when the room closes its speech inputs."
  def hold_source(room, id, token),
    do: with_port(room, &ProbePort.hold_source(&1, room, id, token))

  @doc "Advance only on the room's final successful reopen."
  def commit_source(room, id, token, epoch),
    do: with_port(room, &ProbePort.commit_source(&1, room, id, token, epoch))

  @doc "Stage at most one eligible PCM frame pending its exact SIP send acknowledgement."
  def stage_sip(current, id, pcm),
    do: with_port(current, &ProbePort.stage_sip(&1, current, id, pcm))

  def sent_sip(binding, token, packet),
    do: with_port(binding, &ProbePort.sent_sip(&1, binding, token, packet))

  @doc "Non-blocking. Submissions are dropped under pressure."
  def offer(stage, frame), do: with_port(frame, &ProbePort.offer(&1, stage, frame))

  @doc "The decoded mono signal before any optional re-encoding for recognition."
  def normalized(frame, pcm, rate) do
    with_port(frame, fn port ->
      ProbePort.offer(port, :normalized_input, %{
        frame
        | codec: :linear16,
          sample_rate: rate,
          channels: 1,
          payload: pcm
      })
    end)
  end

  @doc "A validated provider chunk paired with the local converter output."
  def reply(frame, payload, rate) do
    with_port(frame, fn port ->
      ProbePort.offer(port, :provider_reply, %{frame | payload: payload, sample_rate: rate})
      if frame.payload != <<>>, do: ProbePort.offer(port, :converted_reply, frame)
    end)
  end

  @doc "Mark the final decoded samples drained only at normal converter completion."
  def filtered_tail(frame) do
    with_port(frame, fn port ->
      tail = frame |> Map.from_struct() |> Map.put(:filtered_tail, true)
      ProbePort.offer(port, :converted_reply, tail)
    end)
  end

  @doc "Observe the PCM and exact coded packet only after successful handoff."
  def egress(current, connection_id, pcm, packet) do
    with_port(current, fn port ->
      frame =
        Map.merge(current, %{
          participant_id: current.source_participant_id,
          connection_id: connection_id,
          sequence_number: packet.sequence_number,
          timestamp: packet.timestamp,
          codec: :linear16,
          payload: pcm
        })

      ProbePort.offer(port, :egress_pcm, frame)

      ProbePort.offer(port, :egress_rtp, %{
        frame
        | codec: :opus,
          sample_rate: 48000,
          payload: packet.payload
      })
    end)
  end

  defp with_port(%{incarnation_id: key}, operation) do
    case Registry.lookup(ProbeRegistry, key) do
      [{_, port}] -> operation.(port)
      [] -> :ignored
    end
  rescue
    _ -> :ignored
  end

  defp with_port(_, _), do: :ignored

  def evidence(handle, opts \\ []),
    do: request(handle, {:evidence, Keyword.get(opts, :recording) == true})

  def finish(handle), do: request(handle, :finish)

  def close(%__MODULE__{pid: pid, token: token, incarnation_id: id}) do
    case Registry.lookup(ProbeRegistry, id) do
      [{^pid, %{token: ^token} = port}] ->
        ProbePolicy.revoke(port.gate)
        Process.exit(pid, :kill)

      _ ->
        :ok
    end

    :ok
  rescue
    ArgumentError -> :ok
  end

  defp request(%__MODULE__{pid: pid, token: token}, operation) do
    GenServer.call(pid, {token, operation}, 2_000)
  catch
    :exit, _ -> @unavailable
  end

  @impl true
  def init({grant, token}) do
    id = grant.incarnation_id

    with authority when is_pid(authority) <- Authority.whereis(id),
         {:ok, gate} <- Authority.watch_probe(authority, grant),
         port = ProbePort.new(grant, token, authority, gate),
         {:ok, _} <- Registry.register(ProbeRegistry, id, port),
         {:ok, timer} <- :timer.kill_after(grant.ttl_ms, self()) do
      {:ok,
       %{
         port: port,
         token: token,
         owner: Process.monitor(grant.owner),
         authority: Process.monitor(authority),
         timer: timer,
         status: :active,
         expires: port.expires,
         evidence: ProbeEvidence.new()
       }}
    else
      _ -> {:stop, :normal}
    end
  end

  @impl true
  def handle_call({token, operation}, _from, %{token: token} = state) do
    if readable?(state),
      do: execute(operation, state),
      else: {:stop, :normal, @unavailable, state}
  end

  def handle_call(_, _, state), do: {:reply, @unavailable, state}

  defp execute(:finish, state), do: {:reply, :ok, seal(state)}

  defp execute({:evidence, permitted?}, state) do
    result = ProbeEvidence.project(state.evidence, state.port, state.status, permitted?)

    if readable?(state),
      do: {:reply, {:ok, result}, state},
      else: {:stop, :normal, @unavailable, state}
  end

  @impl true
  def handle_info({:observation, token, stage, packet, bytes}, %{token: token} = state) do
    ProbePort.release(state.port, bytes)

    if state.status == :active and readable?(state) do
      {:noreply, %{state | evidence: ProbeEvidence.append(state.evidence, stage, packet)}}
    else
      {:noreply, state}
    end
  end

  def handle_info({:DOWN, ref, :process, _, _}, %{owner: ref} = state),
    do: {:stop, :normal, state}

  def handle_info({:DOWN, ref, :process, _, _}, %{authority: ref} = state),
    do: {:noreply, seal(state)}

  def handle_info(:probe_revoked, state), do: {:stop, :normal, state}
  def handle_info(_, state), do: {:noreply, state}

  @impl true
  def format_status(status) do
    status
    |> Map.put(:state, :probe_capture)
    |> Map.put(:message, :redacted)
    |> Map.put(:reason, :redacted)
    |> Map.put(:log, [])
  end

  defp readable?(state) do
    ProbePolicy.readable?(state.port.gate) and Process.alive?(state.port.owner) and
      System.monotonic_time(:millisecond) < state.expires
  end

  defp seal(%{status: :finished} = state), do: state

  defp seal(state) do
    ProbePolicy.seal(state.port.gate)
    :timer.cancel(state.timer)
    {:ok, timer} = :timer.kill_after(@retention_ms, self())

    %{
      state
      | status: :finished,
        timer: timer,
        expires: System.monotonic_time(:millisecond) + @retention_ms
    }
  end
end
