defmodule Vxpipe.Gateway.AudioQuality.Observer do
  @moduledoc """
  A temporary observer for a network endpoint or a timed consumer. Only
  bounded numeric observations cross the process boundary. The owner never
  calls the observer or waits for history delivery. Lost observations split
  intervals so local overload cannot be counted as network loss.
  """
  use GenServer, restart: :temporary

  alias ExRTCP.Packet.{ReceiverReport, SenderReport}
  alias Vxpipe.CallEngine.AudioQuality
  alias Vxpipe.Gateway.AudioQuality.Stream

  @supervisor Vxpipe.Gateway.AudioQuality.Supervisor
  @limit 128
  @max_restarts 16
  @interval 1000

  def start(identity, leg, profile, mode, options \\ [])

  def start(
        %{tenant_id: _, room_id: _, incarnation_id: _, participant_id: _} = identity,
        leg,
        {transport, codec},
        mode,
        options
      ) do
    counters = :atomics.new(2, [])
    room = Map.take(identity, [:tenant_id, :room_id, :incarnation_id])

    metadata = %{
      participant_id: identity.participant_id,
      leg_id: leg,
      transport: transport,
      codec: codec,
      clock_rate: if(codec == :opus, do: 48_000, else: 8000)
    }

    owner = Keyword.get(options, :owner, self())
    args = {owner, counters, room, metadata, mode, options}

    case DynamicSupervisor.start_child(@supervisor, {__MODULE__, args}) do
      {:ok, pid} -> %{pid: pid, counters: counters}
      _ -> nil
    end
  catch
    :exit, _ -> nil
  end

  def start(_, _, _, _, _), do: nil

  def start_link(args), do: GenServer.start_link(__MODULE__, args)

  def packet(handle, source, seq, timestamp, arrival),
    do: offer(handle, :inbound, {:packet, source, seq, timestamp, arrival})

  def rtcp(nil, _), do: :ok

  def rtcp(handle, %type{reports: blocks, ssrc: source})
      when type in [ReceiverReport, SenderReport] do
    Enum.each(blocks, fn block ->
      report(
        handle,
        source,
        block.ssrc,
        block.last_sequence_number,
        block.total_lost,
        block.jitter
      )
    end)
  end

  def rtcp(_, _), do: :ok

  def report(handle, source, tx, seq, loss, jitter),
    do:
      offer(
        handle,
        :remote,
        {:report, source, tx, seq, loss, jitter, System.monotonic_time(:millisecond)}
      )

  def playout(handle, gap, at), do: offer(handle, :playout, {:playout, gap, at})
  def renegotiate(handle), do: offer(handle, :playout, :restart)
  def finish(nil), do: :ok
  def finish(handle), do: send(handle.pid, :finish)

  defp offer(nil, _, _), do: :ok

  defp offer(%{pid: pid, counters: counters}, kind, observation) do
    if :atomics.add_get(counters, 1, 1) <= @limit do
      send(pid, {:sample, kind, :atomics.get(counters, 2), observation})
    else
      :atomics.sub(counters, 1, 1)
      :atomics.add(counters, 2, 1)
    end
  end

  @impl true
  def init({owner, counters, room, metadata, mode, options}) do
    monitor = Process.monitor(owner)

    {:ok, %{monitor: monitor, counters: counters, identity: metadata},
     {:continue, {room, mode, options}}}
  end

  @impl true
  def handle_continue({room, mode, options}, state) do
    open = Keyword.get(options, :open, &AudioQuality.open/1)

    case open.(room) do
      {:ok, port} ->
        clock = Keyword.get(options, :clock, fn -> System.monotonic_time(:millisecond) end)
        kinds = if mode == :network, do: [:inbound, :remote], else: [:playout]
        next = clock.() + @interval
        timer = Process.send_after(self(), :publish, @interval)

        {:noreply,
         Map.merge(state, %{
           clock: clock,
           next: next,
           timer: timer,
           port: port,
           publish: Keyword.get(options, :publish, &AudioQuality.publish/2),
           sender: Keyword.get(options, :sender),
           streams: Map.new(kinds, &{&1, Stream.new(&1, state.identity.clock_rate)}),
           partial: false,
           dropped: 0,
           restarts: 0
         })}

      {:error, _} ->
        {:stop, :normal, state}
    end
  end

  @impl true
  def handle_info({:sample, kind, dropped, observation}, state) do
    :atomics.sub(state.counters, 1, 1)
    state = if dropped > state.dropped, do: split(state, dropped), else: state
    {:noreply, observe(state, kind, observation)}
  end

  def handle_info(:publish, state) do
    now = state.clock.()

    Process.cancel_timer(state.timer)

    state =
      if now >= state.next, do: publish(%{state | next: now + @interval}, false), else: state

    timer = Process.send_after(self(), :publish, state.next - now)
    {:noreply, %{state | timer: timer}}
  end

  def handle_info(:finish, state), do: {:stop, :normal, publish(state, true)}

  def handle_info({:DOWN, ref, :process, _, reason}, %{monitor: ref} = state) do
    partial = state.partial or reason not in [:shutdown, :normal]
    {:stop, :normal, publish(%{state | partial: partial}, true)}
  end

  defp split(state, dropped) do
    state = %{state | dropped: dropped, partial: true}

    Enum.reduce(Map.keys(state.streams), state, fn kind, acc ->
      restart(acc, kind, Stream.new(kind, acc.identity.clock_rate))
    end)
  end

  defp observe(%{restarts: @max_restarts} = state, _, _), do: %{state | partial: true}

  defp observe(state, :playout, :restart),
    do: restart(state, :playout, Stream.new(:playout, state.identity.clock_rate))

  defp observe(state, :remote, {:report, _, tx, _, _, _, _} = sample) do
    sender = if is_function(state.sender), do: state.sender.(), else: state.sender
    if sender == tx, do: record(%{state | sender: sender}, :remote, sample), else: state
  end

  defp observe(state, kind, sample), do: record(state, kind, sample)

  defp record(state, kind, sample) do
    stream = Map.fetch!(state.streams, kind)

    case Stream.observe(stream, sample) do
      {:ok, updated} ->
        put_in(state.streams[kind], updated)

      {:restart, fresh} ->
        restart(state, kind, fresh)

      :new_source ->
        {:ok, fresh} = Stream.observe(Stream.new(kind, state.identity.clock_rate), sample)
        restart(state, kind, fresh)
    end
  end

  defp restart(%{restarts: @max_restarts} = state, _, _), do: %{state | partial: true}

  defp restart(state, kind, fresh) do
    {_, state} = emit(state, Map.fetch!(state.streams, kind), true)
    %{state | streams: Map.put(state.streams, kind, fresh), restarts: state.restarts + 1}
  end

  defp publish(state, final) do
    Enum.reduce(state.streams, state, fn {kind, stream}, acc ->
      {stream, acc} = emit(acc, stream, final)
      put_in(acc.streams[kind], stream)
    end)
  end

  defp emit(
         %{identity: %{transport: transport}} = state,
         %{kind: :playout, first: nil} = stream,
         _
       )
       when transport != :websocket, do: {stream, state}

  defp emit(state, stream, final) do
    partial = state.partial or :atomics.get(state.counters, 2) > 0
    sample = Stream.snapshot(stream, state.identity, state.clock.(), final, partial)
    result = state.publish.(state.port, sample)
    {%{stream | sequence: sample.sequence}, %{state | partial: partial or result != :ok}}
  end
end
