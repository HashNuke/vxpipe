defmodule Vxpipe.CallEngine.Speech.STTEndpointTimer do
  @moduledoc false
  alias Vxpipe.CallEngine.Media.Ingress
  alias Vxpipe.CallEngine.Speech.Channel

  @stall_timeout_ms 5_000
  @window_samples 512

  def await_ingress(state, token) do
    consumer = state.allocation.consumer || Channel.input_consumer(state.channel)

    case Ingress.endpoint_barrier(consumer, token) do
      :unbound ->
        :unbound

      :ok ->
        watchdog = Process.send_after(self(), {:endpoint_stalled, token}, @stall_timeout_ms)
        %{state | endpoint_timer: {watchdog, token}, endpoint_barrier: :ingress}
    end
  end

  def await_windows(state) do
    # Capture a fixed position. A final partial window cannot require future audio.
    in_flight =
      if state.inference && state.inference_epoch == state.recognition_epoch, do: 1, else: 0

    windows = in_flight + div(byte_size(state.pending_pcm), 2 * @window_samples)
    %{state | endpoint_barrier: {:samples, state.stream.samples + windows * @window_samples}}
  end

  def source_changed(%{endpoint_barrier: nil} = state), do: state
  def source_changed(state), do: arm(state, :pre_onset, state.endpoint_hangover)

  def arm(state, phase, timeout) do
    state = cancel(state)
    token = make_ref()
    timer = Process.send_after(self(), {:local_endpoint, phase, token}, timeout)
    %{state | endpoint_timer: {timer, token}}
  end

  def cancel(%{endpoint_timer: nil} = state), do: state

  def cancel(%{endpoint_timer: {timer, _token}} = state) do
    Process.cancel_timer(timer)
    %{state | endpoint_timer: nil, endpoint_barrier: nil}
  end

  def update_orphan(state, emissions) do
    cond do
      is_nil(state.turns.active) or match?(%{speaking?: true}, state.boundary) ->
        if state.orphan, do: Process.cancel_timer(elem(state.orphan, 0))
        %{state | orphan: nil}

      Enum.any?(emissions, fn {kind, _} -> kind in [:speech_started, :transcript] end) ->
        arm_orphan(state)

      true ->
        state
    end
  end

  defp arm_orphan(%{turns: %{active: nil}} = state), do: state

  defp arm_orphan(state) do
    if state.orphan, do: Process.cancel_timer(elem(state.orphan, 0))
    token = make_ref()
    timer = Process.send_after(self(), {:orphan, token}, state.boundary_timeout)
    %{state | orphan: {timer, token}}
  end
end
