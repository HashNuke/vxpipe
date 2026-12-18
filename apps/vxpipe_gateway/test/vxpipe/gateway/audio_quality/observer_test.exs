defmodule Vxpipe.Gateway.AudioQuality.ObserverTest do
  use ExUnit.Case, async: true

  alias Vxpipe.Gateway.AudioQuality.Observer

  @identity %{
    tenant_id: "tenant",
    room_id: "room",
    incarnation_id: "incarnation",
    participant_id: "caller",
    secret: "credential"
  }
  @room Map.take(@identity, [:tenant_id, :room_id, :incarnation_id])

  test "publishes cumulative snapshots at most once per second, then a final stale snapshot" do
    {observer, time} = start_observing()
    Observer.packet(observer, 12, 1, 0, 0)
    Observer.packet(observer, 12, 3, 320, 40_000)
    tick(observer, time, 999)
    refute_received {:sample, _}
    tick(observer, time, 1000)

    assert_received {:sample,
                     %{
                       direction: :inbound,
                       observation: :local,
                       transport: :sip,
                       codec: :pcmu,
                       clock_rate: 8000,
                       participant_id: "caller",
                       leg_id: "leg",
                       expected: 3,
                       received: 2,
                       missing: 1,
                       start_ms: 0,
                       end_ms: 40,
                       partial: false,
                       stale: false,
                       final: false,
                       sequence: 1,
                       stream_epoch: epoch
                     } = sample}

    refute inspect(sample) =~ "credential"

    assert_received {:sample,
                     %{
                       direction: :outbound,
                       observation: :remote,
                       expected: nil,
                       received: nil,
                       jitter_ms: nil,
                       underruns: nil,
                       stale: false
                     }}

    tick(observer, time, 1200)
    refute_received {:sample, _}
    :atomics.put(time, 1, 12_000)
    Observer.finish(observer)

    assert_receive {:sample,
                    %{
                      direction: :inbound,
                      sequence: 2,
                      final: true,
                      stream_epoch: ^epoch,
                      stale: true,
                      end_ms: 40
                    }}
  end

  test "an incomplete identity disables observation without failing the media owner" do
    assert Observer.start(%{}, "leg", {:sip, :pcmu}, :network) == nil
  end

  test "an early timer is rearmed and publishes at the next deadline" do
    parent = self()
    time = :atomics.new(1, [])

    observer =
      Observer.start(@identity, "leg", {:sip, :pcmu}, :network,
        clock: fn ->
          now = :atomics.get(time, 1)
          send(parent, {:clock, now})
          now
        end,
        open: fn @room -> {:ok, parent} end,
        publish: fn pid, snapshot ->
          send(pid, {:sample, snapshot})
          :ok
        end
      )

    assert_receive {:clock, 0}
    :atomics.put(time, 1, 900)
    assert_receive {:clock, 900}, 2000
    :atomics.put(time, 1, 1000)
    assert_receive {:sample, %{sequence: 1}}, 500
    Observer.finish(observer)
  end

  test "isolates stream restarts and remote reporting sources, rejecting unrelated SSRCs" do
    {observer, _} = start_observing()
    Observer.packet(observer, 21, 10000, 0, 0)
    Observer.packet(observer, 21, 7, 0, 20_000)
    Observer.packet(observer, 21, 8, 160, 40_000)
    assert_receive {:sample, %{direction: :inbound, expected: 1, final: true, stream_epoch: old}}
    Observer.report(observer, 21, 99, 80, 5, 8000)
    Observer.report(observer, 21, 123, 10, 0, 40)
    Observer.report(observer, 21, 123, 20, 1, 80)
    Observer.finish(observer)

    assert_receive {:sample,
                    %{direction: :inbound, expected: 2, final: true, stream_epoch: fresh}}

    refute fresh == old

    assert_receive {:sample,
                    %{
                      direction: :outbound,
                      observation: :remote,
                      expected: 10,
                      missing: 1,
                      jitter_ms: 10.0,
                      peak_jitter_ms: 10.0
                    }}
  end

  test "duplicates and restart probation cannot stretch the old epoch across silence" do
    {observer, _} = start_observing()
    Observer.packet(observer, 21, 10000, 0, 0)
    Observer.packet(observer, 21, 10000, 0, 11_000_000)
    Observer.packet(observer, 21, 7, 0, 12_000_000)
    Observer.packet(observer, 21, 8, 160, 12_020_000)
    Observer.finish(observer)
    assert_receive {:sample, %{direction: :inbound, start_ms: 0, end_ms: 0}}
    assert_receive {:sample, %{direction: :inbound, start_ms: 12_000, end_ms: 12_020}}
  end

  test "observation remains bounded while suspended and an observation gap is partial" do
    {observer, _} = start_observing()
    pid = observer.pid
    :sys.suspend(pid)

    try do
      for seq <- 1..10_000, do: Observer.packet(observer, 5, seq, seq * 160, seq * 20_000)
      assert {:message_queue_len, depth} = Process.info(pid, :message_queue_len)
      assert depth <= 128
    after
      :sys.resume(pid)
    end

    _ = :sys.get_state(pid)
    Observer.packet(observer, 5, 10_001, 1_600_160, 200_020_000)
    Observer.finish(observer)
    assert_receive {:sample, %{direction: :inbound, final: true, partial: true, missing: 0}}
  end

  test "owner loss releases the observer and marks incomplete measurements" do
    owner = start_supervised!({Agent, fn -> nil end})
    {observer, _} = start_observing(owner)
    monitor = Process.monitor(observer.pid)
    Observer.packet(observer, 21, 10000, 0, 0)
    _ = :sys.get_state(observer.pid)
    Process.exit(owner, :kill)
    assert_receive {:sample, %{direction: :inbound, final: true, partial: true}}
    assert_receive {:DOWN, ^monitor, :process, _, :normal}
  end

  defp start_observing(owner \\ self()) do
    parent = self()
    time = :atomics.new(1, [])

    observer =
      Observer.start(@identity, "leg", {:sip, :pcmu}, :network,
        owner: owner,
        sender: 123,
        clock: fn -> :atomics.get(time, 1) end,
        open: fn @room -> {:ok, parent} end,
        publish: fn pid, snapshot ->
          send(pid, {:sample, snapshot})
          :ok
        end
      )

    _ = :sys.get_state(observer.pid)
    {observer, time}
  end

  defp tick(observer, time, now) do
    :atomics.put(time, 1, now)
    send(observer.pid, :publish)
    _ = :sys.get_state(observer.pid)
  end
end
