defmodule Vxpipe.Persistence.AudioQualityStoreTest do
  use Vxpipe.Persistence.DataCase, async: false

  alias Vxpipe.CallEngine.Archive.Fact
  alias Vxpipe.CallEngine.AudioQuality
  alias Vxpipe.Calls
  alias Vxpipe.Calls.InstallationOperator
  alias Vxpipe.Persistence.{ArchiveStore, EctoStorage, Repo}
  alias Vxpipe.Persistence.TestTelephonyAdmissionFixture, as: Fixture

  def one(_query), do: raise(DBConnection.ConnectionError, message: "unavailable")

  test "a database failure is isolated to the optional quality result" do
    assert {:error, :repository_unavailable} =
             Vxpipe.Persistence.AudioQualityStore.fetch(
               __MODULE__,
               "tenant",
               Ecto.UUID.generate(),
               128
             )
  end

  setup do
    data = Fixture.new()
    Fixture.publish(data, Fixture.source())
    options = Keyword.put(data.options, :archive_repository, {ArchiveStore, Repo})
    {:ok, claim} = Fixture.incoming(data, options)
    incarnation = "incarnation"

    {:ok, running} =
      Calls.mark_incoming_telephony_started(claim, incarnation, DateTime.utc_now(), options)

    call = running.call

    {:ok, principal} =
      Calls.operator_call_access(InstallationOperator.authority(), call.tenant_key)

    identity = %{
      tenant_id: call.tenant_key,
      call_id: call.id,
      room_id: call.room_id,
      incarnation_id: incarnation
    }

    snapshot = %{
      participant_id: claim.participant_id,
      leg_id: "leg-a",
      stream_epoch: "audio-a",
      direction: :outbound,
      observation: :remote,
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

    assert {:ok, record} = AudioQuality.new(identity, snapshot)
    %{record: record, call: call, principal: principal, options: options}
  end

  test "ownership is checked before writes and reads, with no change to legacy facts", c do
    assert {:ok, %{streams: []}} = Calls.fetch_audio_quality(c.principal, c.call.id, c.options)

    assert {:discard, :call_not_found} =
             EctoStorage.write(c.options, %{c.record | tenant_id: "other"})

    assert {:discard, :call_room_mismatch} =
             EctoStorage.write(c.options, %{c.record | room_id: Ecto.UUID.generate()})

    assert {:discard, :call_incarnation_mismatch} =
             EctoStorage.write(c.options, %{c.record | incarnation_id: "old"})

    assert {:discard, :invalid_audio_quality} =
             EctoStorage.write(c.options, %{
               c.record
               | snapshot: Map.put(c.record.snapshot, :audio, "private")
             })

    assert :ok = EctoStorage.write(c.options, c.record)

    assert {:error, :call_not_found} =
             Calls.fetch_audio_quality(
               %{c.principal | tenant_key: "other"},
               c.call.id,
               c.options
             )

    assert {:ok, %{streams: [%{transport: "sip", jitter_ms: 2.0, partial: false}]}} =
             Calls.fetch_audio_quality(c.principal, c.call.id, c.options)

    assert {:ok, []} = Calls.fetch_call_facts(c.principal, c.call.id, c.options)
  end

  test "a verified room can finish reporting after the call fails", c do
    Vxpipe.Persistence.Schema.Call
    |> Repo.get_by!(public_id: c.call.id)
    |> Vxpipe.Persistence.Schema.Call.failure_changeset(:session_start_failed, DateTime.utc_now())
    |> Repo.update!()

    final = %{c.record | snapshot: %{c.record.snapshot | final: true}}

    assert {:discard, :call_incarnation_mismatch} =
             EctoStorage.write(c.options, %{final | incarnation_id: "stale"})

    assert :ok = EctoStorage.write(c.options, final)

    assert {:ok, %{streams: [%{final: true, expected: 50}]}} =
             Calls.fetch_audio_quality(c.principal, c.call.id, c.options)
  end

  test "retries and stale updates cannot replace a final snapshot or hide a gap", c do
    record = c.record

    for seq <- [1, 1, 3, 2, 4, 4, 5] do
      snapshot = %{
        record.snapshot
        | sequence: seq,
          final: seq == 4,
          expected: seq * 50,
          received: seq * 50 - 1
      }

      assert :ok = EctoStorage.write(c.options, %{record | snapshot: snapshot})
    end

    assert {:ok, %{streams: [%{sequence: 4, partial: true, final: true, expected: 200}]}} =
             Calls.fetch_audio_quality(c.principal, c.call.id, c.options)
  end

  test "transfers, renegotiation, direction and local playout are independent through closure",
       c do
    record = c.record
    stream = record.snapshot

    playout = %{
      stream
      | observation: :local,
        buffer: "direct_playout",
        expected: nil,
        received: nil,
        missing: nil,
        jitter_ms: nil,
        peak_jitter_ms: nil,
        underruns: 1,
        missing_audio_ms: 60
    }

    for snapshot <- [
          stream,
          playout,
          %{stream | direction: :inbound},
          %{stream | leg_id: "leg-b"},
          %{stream | stream_epoch: "audio-b"}
        ] do
      assert :ok = EctoStorage.write(c.options, %{record | snapshot: snapshot})
    end

    closure =
      Fact.new!(
        id: "closure",
        kind: :archive_stream_closed,
        sequence: 1,
        tenant_id: record.tenant_id,
        call_id: record.call_id,
        room_id: record.room_id,
        incarnation_id: record.incarnation_id,
        occurred_at: DateTime.utc_now(),
        source_policy: %{"revision" => 0},
        payload: %{"source_reason" => "normal"}
      )

    assert :ok = EctoStorage.write(c.options, closure)

    assert :ok =
             EctoStorage.write(c.options, %{
               record
               | snapshot: %{playout | sequence: 2, final: true}
             })

    assert {:ok, %{streams: streams}} =
             Calls.fetch_audio_quality(c.principal, c.call.id, c.options)

    assert length(streams) == 5
    assert Enum.count(streams, & &1.partial) == 4

    assert [%{missing_audio_ms: 60, underruns: 1, partial: false}] =
             Enum.filter(streams, & &1.final)
  end
end
