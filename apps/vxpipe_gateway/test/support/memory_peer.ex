defmodule Vxpipe.Gateway.MemoryPeer do
  use GenServer

  alias Vxpipe.Gateway.Telephony.{Leg, OutgoingLeg, TransportReadiness}

  def start_link(observer), do: GenServer.start_link(__MODULE__, observer)
  def dispatch(peer, event), do: GenServer.call(peer, {:dispatch, event}, 5_000)

  @impl true
  def init(observer), do: {:ok, %{observer: observer}}

  @impl true
  def handle_info({:telephony_attached, direction, binding}, state) do
    Process.monitor(binding.leg)
    send(state.observer, {:attached, binding})

    {:noreply,
     Map.merge(state, %{
       binding: binding,
       stream_id: "direct",
       direction: direction,
       readiness_resource: TransportReadiness.new(binding)
     })}
  end

  def handle_info({:vxpipe_phone_readiness, receiver, ref}, state) do
    TransportReadiness.reply(state, receiver, ref)
    {:noreply, state}
  end

  def handle_info({:vxpipe_playback_command, "direct", action, receiver, ref}, state)
      when action in [:clear, :drain] do
    send(receiver, {:vxpipe_playback_ack, ref, :ok})
    {:noreply, state}
  end

  def handle_info({:vxpipe_telnyx_socket_send, _}, _state), do: raise("unexpected socket output")

  def handle_info(message, state) do
    send(state.observer, message)
    {:noreply, state}
  end

  @impl true
  def handle_call({:dispatch, event}, _, state) do
    module = if state.direction == :incoming, do: Leg, else: OutgoingLeg
    {:reply, module.dispatch(state.binding.leg, event, 3_000), state}
  end
end
