defmodule Vxpipe.CallEngine.AudioQualityTest do
  use ExUnit.Case, async: true
  alias Vxpipe.CallEngine.{AudioQuality, CallVariablesFixture, TestCallStartup}
  alias Vxpipe.CallEngine.Archive.Handoff

  @snapshot %{
    participant_id: "caller",
    leg_id: "leg-a",
    stream_epoch: "audio-a",
    direction: :inbound,
    observation: :local,
    transport: :sip,
    codec: :pcmu,
    clock_rate: 8_000,
    sequence: 1,
    final: false,
    partial: false,
    start_ms: -10_000,
    end_ms: -9_000,
    stale: false,
    expected: 50,
    received: 49,
    missing: 1,
    jitter_ms: 2.0,
    peak_jitter_ms: 4.0,
    underruns: nil,
    missing_audio_ms: nil,
    buffer: nil
  }

  def write(owner, %{snapshot: _} = record) do
    send(owner, {:quality_write, self(), record})

    receive do
      {:write_result, result} -> result
    end
  end

  def write(owner, record) do
    send(owner, {:history, record})
    :ok
  end

  setup do
    plan = CallVariablesFixture.resolved_plan()

    archive = [
      enabled: true,
      writer: {__MODULE__, self()},
      maximum_pending_facts: 8,
      retry_delay_ms: 1,
      drain_timeout_ms: 2_000
    ]

    assert {:ok, room} = TestCallStartup.start_call(plan, archive: archive)
    %{room: room, plan: plan}
  end

  test "only the current incarnation can open a bounded, privacy-safe history port", context do
    assert {:error, :unavailable} = AudioQuality.open(%{context.room | incarnation_id: "old"})
    assert {:error, :unavailable} = AudioQuality.open(%{context.room | tenant_id: "other"})
    assert {:ok, port} = AudioQuality.open(context.room)

    for invalid <- [
          Map.put(@snapshot, :address, "private"),
          %{@snapshot | buffer: "private"},
          %{@snapshot | leg_id: "sip:user@example.test"},
          %{@snapshot | sequence: 0},
          %{@snapshot | transport: :websocket},
          %{@snapshot | missing: 2},
          %{@snapshot | peak_jitter_ms: 0.1},
          %{@snapshot | clock_rate: 48_000}
        ] do
      assert {:error, :invalid_snapshot} = AudioQuality.publish(port, invalid)
    end

    assert :ok = AudioQuality.publish(port, @snapshot)
    assert_receive {:quality_write, writer, record}
    assert record.call_id == context.plan.call_id
    assert record.tenant_id == context.plan.tenant_id
    assert record.incarnation_id == context.room.incarnation_id
    assert record.snapshot == @snapshot
    refute inspect(record) =~ "leg-a"
    send(writer, {:write_result, :ok})
  end

  test "the coverage duration is safe to publish to the browser", context do
    assert {:ok, port} = AudioQuality.open(context.room)
    snapshot = %{@snapshot | start_ms: -9_007_199_254_740_991, end_ms: 10}
    assert {:error, :invalid_snapshot} = AudioQuality.publish(port, snapshot)
  end

  test "a killed observer queue cannot strand a blocked writer", context do
    assert {:ok, port} = AudioQuality.open(context.room)
    assert :ok = AudioQuality.publish(port, @snapshot)
    assert_receive {:quality_write, writer, _}
    monitor = Process.monitor(writer)
    Process.exit(port.handoff.subscriber, :kill)
    assert_receive {:DOWN, ^monitor, :process, ^writer, _}, 1_000
  end

  test "an unresponsive writer is terminated before retrying an unchanged delivery", context do
    assert {:ok, port} = AudioQuality.open(context.room)
    assert :ok = AudioQuality.publish(port, @snapshot)
    assert_receive {:quality_write, writer, record}
    monitor = Process.monitor(writer)
    assert_receive {:DOWN, ^monitor, :process, ^writer, :killed}, 2_000
    assert_receive {:quality_write, retry, ^record}
    send(retry, {:write_result, :ok})
  end

  test "blocked storage, worker death and exhausted retries cannot block the next stream",
       context do
    owner = self()

    observer =
      start_supervised!(
        {Task,
         fn ->
           {:ok, port} = AudioQuality.open(context.room)
           send(owner, {:port, port})

           receive do
             :finish -> :ok
           end
         end}
      )

    assert_receive {:port, port}
    handoff = port.handoff
    monitor = Process.monitor(handoff.subscriber)
    assert :ok = AudioQuality.publish(port, @snapshot)
    assert_receive {:quality_write, writer, record}

    for sequence <- 2..handoff.capacity do
      assert :ok = AudioQuality.publish(port, %{@snapshot | sequence: sequence})
    end

    assert {:error, :full} = AudioQuality.publish(port, %{@snapshot | sequence: 99})
    assert_receive {:history, %{kind: :room_opened}}

    Process.exit(observer, :kill)
    send(writer, {:write_result, {:retry, :storage_offline}})
    assert_receive {:quality_write, retry, ^record}
    send(retry, {:write_result, {:retry, :storage_offline}})

    for sequence <- 2..handoff.capacity do
      assert_receive {:quality_write, next, %{snapshot: %{sequence: ^sequence}}}
      send(next, {:write_result, :ok})
    end

    assert_receive {:DOWN, ^monitor, :process, _, :normal}
    assert %{pending: 0, discarded: 1, overflow: 1, retries: 1} = Handoff.stats(handoff)
    assert {:error, :unavailable} = AudioQuality.publish(port, @snapshot)
  end
end
