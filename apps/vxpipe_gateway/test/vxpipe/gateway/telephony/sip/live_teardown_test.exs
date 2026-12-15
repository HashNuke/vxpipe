defmodule Vxpipe.Gateway.Telephony.SIP.LiveTeardownTest do
  use ExUnit.Case, async: true
  alias Vxpipe.Gateway.TestSIPCall
  alias Vxpipe.CallEngine.Telephony.Event

  @moduletag :tmp_dir

  test "a CLI stop requests hangup on both exact attempts", %{tmp_dir: dir} do
    stop = Path.join(dir, "stop")
    guard = start_supervised!({TestSIPCall, {self(), stop}})
    attach(guard, :incoming, "in")
    attach(guard, :outgoing, "out")
    assert {:ok, started, 0} = DateTime.from_iso8601(File.read!(stop <> ".started"))
    assert DateTime.diff(DateTime.utc_now(), started) >= 3
    refute File.exists?(stop <> ".answered")
    :ok = event(guard, "out", :answered)
    assert File.exists?(stop <> ".answered")
    File.touch!(stop)

    for id <- ["in", "out"] do
      assert_receive {:telephony_end, ^guard, ^id, :hangup}, 1000

      assert :ok = event(guard, id, :ended)
    end

    assert {:error, :ended} = TestSIPCall.hangup(guard, "in")
    assert :ok = TestSIPCall.close(guard)
    refute_received {:telephony_end, _, _, _}
  end

  test "a CLI stop before submission prevents dialing and skips carrier polling", %{tmp_dir: dir} do
    stop = Path.join(dir, "stop")
    File.touch!(stop)
    guard = start_supervised!({TestSIPCall, {self(), stop}})

    assert {:error, :stopping} =
             TestSIPCall.attach(guard, :outgoing, self(), %{client_state_leg_id: "out"})

    refute_received {:telephony_attached, _, _}
    refute File.exists?(stop <> ".started")
  end

  test "a disappearing observer still ends an attached leg", %{tmp_dir: dir} do
    observer = start_supervised!({Agent, fn -> :ok end})
    guard = start_supervised!({TestSIPCall, {observer, Path.join(dir, "stop")}})
    attach(guard, :outgoing, "out")
    stop_supervised!(Agent)
    assert_receive {:telephony_end, ^guard, "out", :hangup}, 1000
  end

  test "an owner disappearing without a terminal event cannot confirm teardown", %{tmp_dir: dir} do
    guard = start_supervised!({TestSIPCall, {self(), Path.join(dir, "stop")}})

    owner =
      start_supervised!(
        {Task,
         fn ->
           receive do
             {:telephony_attached, _, _} -> :ok
           end
         end}
      )

    attach(guard, :outgoing, "out")

    assert :ok =
             TestSIPCall.attach(guard, :incoming, owner, %{leg: guard, client_state_leg_id: "in"})

    assert_receive :unconfirmed_sip_end
    assert_receive {:telephony_end, ^guard, "out", :hangup}
    assert :ok = event(guard, "out", :ended)
    assert {:error, :unconfirmed_sip_end} = TestSIPCall.close(guard)
  end

  defp event(guard, id, kind) do
    GenServer.call(
      guard,
      {:event,
       %Event{
         leg_id: id,
         kind: kind,
         provider: :telnyx,
         provider_call_control_id: nil,
         occurred_at: DateTime.utc_now(),
         end_reason: if(kind == :ended, do: :hangup)
       }}
    )
  end

  defp attach(guard, direction, id) do
    :ok =
      TestSIPCall.attach(guard, direction, self(), %{
        remote_attempt_id: id,
        leg: guard,
        client_state_leg_id: id
      })

    assert_receive {:telephony_attached, ^direction, %{remote_attempt_id: ^id}}
  end
end
