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
    do:
      OutgoingLegLifecycle.cancel(
        %{state | staff_ring: nil, staff_ring_expired?: is_nil(state.cancel_reason)},
        :transfer_cancelled
      )

  def report_release(%{request: request} = state, event) do
    if is_reference(request.entry_attempt) and is_pid(request.room_owner) do
      confirmed_failure = event.connection_failed? and is_nil(state.cancel_reason)

      reason =
        release_reason(
          state.staff_ring_expired?,
          event.callee_declined?,
          confirmed_failure,
          event.end_reason
        )

      send(request.room_owner, {:vxpipe_staff_released, request.entry_attempt, self(), reason})
    end
  end

  def release_reason(true, _, _, _), do: :no_answer
  def release_reason(_, true, _, _), do: :rejected
  def release_reason(_, _, true, :failed), do: :connection_failed
  def release_reason(_, _, _, reason), do: reason
end
