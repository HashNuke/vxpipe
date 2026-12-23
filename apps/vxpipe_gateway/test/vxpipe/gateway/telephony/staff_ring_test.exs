defmodule Vxpipe.Gateway.Telephony.StaffRingTest do
  use ExUnit.Case, async: true

  alias Vxpipe.Gateway.Telephony.StaffRing

  test "the same phone keeps its duration within the remaining transfer budget" do
    for {role, remaining, expected} <- [
          {:primary, nil, 15_000},
          {:backup, nil, 15_000},
          {:transfer, 10_000, 10_000},
          {:transfer, 15_000, 15_000},
          {:transfer, 20_000, 15_000}
        ] do
      attempt = if role == :transfer, do: nil, else: make_ref()

      state = %{
        monotonic_clock: fn -> 200 end,
        staff_ring: nil,
        request: %{purpose: :transfer, entry_attempt: attempt, ring_timeout_ms: 15_000},
        deadline_ms: if(remaining, do: 200 + remaining)
      }

      assert {:ok, ringing} = StaffRing.start(state)
      {deadline, timer} = ringing.staff_ring
      assert deadline == 200 + expected
      assert %{staff_ring: nil} = StaffRing.answer(ringing, deadline - 1)
      assert Process.read_timer(timer) == false
    end
  end

  test "an omitted duration leaves the original transfer deadline in charge" do
    state = %{
      deadline_ms: 12_345,
      staff_ring: nil,
      request: %{purpose: :transfer, ring_timeout_ms: nil}
    }

    assert {:ok, ^state} = StaffRing.start(state)
  end
end
