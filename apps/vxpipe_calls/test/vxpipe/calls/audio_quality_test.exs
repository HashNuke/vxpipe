defmodule Vxpipe.Calls.AudioQualityTest do
  use ExUnit.Case, async: true

  alias Vxpipe.Calls
  alias Vxpipe.Calls.{InstallationOperator, Principal}

  @snapshot %{
    participant_id: "caller",
    leg_id: "leg-a",
    stream_epoch: "audio-a",
    direction: "inbound",
    observation: "local",
    transport: "sip",
    codec: "pcmu",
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

  def fetch_audio_quality({owner, result}, tenant, call_id, limit) do
    send(owner, {:read, tenant, call_id, limit})
    {:ok, result}
  end

  setup do
    {:ok, access} = Calls.operator_call_access(InstallationOperator.authority(), "tenant-1")
    %{access: access}
  end

  test "G722 and PCMU share an RTP clock but retain separate quality reports", c do
    rows =
      for codec <- ["g722", "pcmu"],
          do: %{
            observed_at: DateTime.utc_now(),
            snapshot: %{@snapshot | codec: codec, stream_epoch: codec}
          }

    assert {:ok, %{streams: streams}} =
             Calls.fetch_audio_quality(c.access, "call", options(true, rows))

    assert length(streams) == 2
  end

  test "read access pins the tenant, and old calls have no fabricated streams", c do
    options = options(false, [])

    assert {:error, :invalid_audio_quality_request} =
             Calls.fetch_audio_quality(nil, "call", options)

    assert {:error, :invalid_audio_quality_request} =
             Calls.fetch_audio_quality(c.access, "", options)

    actor = %Principal{tenant_key: "tenant-1", api_key_id: "k", scopes: MapSet.new([:admin])}
    assert {:error, :insufficient_scope} = Calls.fetch_audio_quality(actor, "call", options)
    refute_received {:read, _, _, _}

    assert {:ok, %{call_id: "call", streams: []}} =
             Calls.fetch_audio_quality(
               c.access,
               "call",
               Keyword.put(options, :tenant_key, "other")
             )

    assert_received {:read, "tenant-1", "call", limit}
    assert limit == 129
  end

  test "a legacy repository cannot break ordinary inspection", c do
    assert {:error, :repository_unavailable} =
             Calls.fetch_audio_quality(c.access, "call",
               archive_repository: {Vxpipe.Calls.TestArchiveRepository, nil}
             )
  end

  test "truncating a large call preserves a visible gap", c do
    streams =
      Enum.map(1..129, fn index ->
        %{
          observed_at: DateTime.utc_now(),
          snapshot: %{@snapshot | stream_epoch: "epoch-#{index}"}
        }
      end)

    assert {:ok, report} = Calls.fetch_audio_quality(c.access, "call", options(false, streams))
    assert length(report.streams) == 128
    assert Enum.all?(report.streams, & &1.partial)
  end

  test "a stopped publisher becomes partial and stale but final measurements do not age", c do
    now = DateTime.utc_now()
    earlier = DateTime.add(now, -30)
    active = %{observed_at: now, snapshot: @snapshot}
    lost = %{observed_at: earlier, snapshot: %{@snapshot | stream_epoch: "lost"}}
    final = %{observed_at: earlier, snapshot: %{@snapshot | stream_epoch: "done", final: true}}

    assert {:ok, %{streams: [live, stopped, done]}} =
             Calls.fetch_audio_quality(c.access, "call", options(false, [active, lost, final]))

    assert live == @snapshot
    assert stopped.partial and stopped.stale
    assert done == final.snapshot

    assert {:ok, %{streams: [%{partial: true}]}} =
             Calls.fetch_audio_quality(c.access, "call", options(true, [active]))
  end

  test "the reader rejects unknown fields and enums before disclosure", c do
    for invalid <- [
          Map.put(@snapshot, :transcript, "private"),
          %{@snapshot | transport: "private"}
        ] do
      input = options(false, [%{observed_at: DateTime.utc_now(), snapshot: invalid}])
      assert {:error, :invalid_audio_quality} = Calls.fetch_audio_quality(c.access, "call", input)
    end
  end

  defp options(ended, streams),
    do: [archive_repository: {__MODULE__, {self(), %{ended: ended, streams: streams}}}]
end
