defmodule Vxpipe.Gateway.Telephony.StaffRing do
  @moduledoc "A carrier answer must precede the staff deadline, even when the timer is queued."
  alias Vxpipe.Gateway.Telephony.OutgoingLegLifecycle

  def start(%{request: %{purpose: :transfer, ring_timeout_ms: timeout}} = state)
      when is_integer(timeout) do
    now = state.monotonic_clock.()
    deadline = min(now + timeout, state.deadline_ms || now + timeout)

    if now < deadline do
      timer = Process.send_after(self(), :staff_ring_elapsed, deadline - now)
      {:ok, %{state | staff_ring: {deadline, timer}}}
    else
      :expired
    end
  end

  def start(state), do: {:ok, state}

  def answered_in_time?(now, deadline), do: now < deadline

  def answer(%{staff_ring: {deadline, timer}} = state, verified_at) do
    Process.cancel_timer(timer)

    if answered_in_time?(verified_at, deadline),
      do: %{state | staff_ring: nil},
      else: expire(state)
  end

  def expire(%{staff_ring: nil} = state), do: state

  def expire(state),
    do: OutgoingLegLifecycle.cancel(%{state | staff_ring: nil}, :transfer_cancelled)
end
