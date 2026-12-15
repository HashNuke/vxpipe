defmodule Vxpipe.Persistence.TelephonyCallStoreTest do
  use Vxpipe.Persistence.DataCase, async: false

  alias Vxpipe.CallEngine.Telephony.Event
  alias Vxpipe.Calls
  alias Vxpipe.Calls.Administration
  alias Vxpipe.Persistence.{CallStore, CredentialStore, FlowStore, Repo}
  alias Vxpipe.Persistence.Schema.{Call, TelephonyLeg}

  @tenant_key "AAAAAAAAAAAAAAAA"
  @now ~U[2026-09-11 10:15:00.000000Z]
  @started_at ~U[2026-09-11 10:15:01.000000Z]

  setup do
    options = [
      credential_repository: {CredentialStore, Repo},
      flow_repository: {FlowStore, Repo},
      call_repository: {CallStore, Repo},
      tenant_key_generator: fn -> @tenant_key end,
      uuid_generator:
        sequence([
          "11111111-1111-4111-8111-111111111111",
          "22222222-2222-4222-8222-222222222222"
        ]),
      api_key_generator: fn -> "vxp_test-secret-value" end,
      registries: registries(),
      now: @now,
      actor_id_generator: fn -> "actor-phone-ingress" end,
      call_id_generator: fn -> "33333333-3333-4333-8333-333333333333" end,
      room_id_generator: fn -> "44444444-4444-4444-8444-444444444444" end
    ]

    assert {:ok, tenant, _issued} =
             Administration.bootstrap_tenant("Example tenant", [:admin], options)

    options =
      Keyword.put(
        options,
        :telephony_service_repository,
        Vxpipe.Calls.TestTelephonyServiceRepository.repository([tenant])
      )

    assert {:ok, draft} = Calls.save_flow(tenant.key, flow_input(), options)

    assert {:ok, _published} =
             Calls.publish_flow(tenant.key, draft.flow_id, 1, options)

    %{tenant: tenant, options: options}
  end

  test "rolling deploys retain the legacy plan shape until all readers upgrade", context do
    alias Vxpipe.Persistence.ResolvedPlanCodec
    key = :write_telephony_connection_types
    prior = Application.fetch_env(:vxpipe_calls, key)

    on_exit(fn ->
      case prior do
        {:ok, value} -> Application.put_env(:vxpipe_calls, key, value)
        :error -> Application.delete_env(:vxpipe_calls, key)
      end
    end)

    Application.put_env(:vxpipe_calls, key, false)
    scope = {:tenant, context.tenant.key}

    assert {:ok, claim} =
             Calls.claim_incoming_telephony(
               scope,
               "primary-phone",
               incoming_event(),
               context.options
             )

    row = Repo.one!(Call)
    old = :erlang.binary_to_term(row.resolved_plan, [:safe])
    ref = Map.fetch!(old.participants, claim.participant_ref).telephony_service
    refute Map.has_key?(ref, :connection_type)
    refute Map.has_key?(ref, :configuration_revision)

    refute Map.has_key?(
             Map.fetch!(old.participants, claim.participant_ref).connection,
             :connection_type
           )

    assert row.plan_digest == :crypto.hash(:sha256, row.resolved_plan)

    Application.put_env(:vxpipe_calls, key, true)
    assert {:ok, plan} = ResolvedPlanCodec.decode(row.resolved_plan)
    original = Map.fetch!(plan.participants, claim.participant_ref)
    assert original.connection.connection_type == nil
    typed = %{original | connection: %{original.connection | connection_type: "sip"}}
    sip_plan = %{plan | participants: Map.put(plan.participants, claim.participant_ref, typed)}
    assert {:ok, ^sip_plan} = ResolvedPlanCodec.decode(ResolvedPlanCodec.encode(sip_plan))

    assert Map.fetch!(plan.participants, claim.participant_ref).telephony_service.connection_type ==
             nil

    assert {:duplicate, replay} =
             Calls.claim_incoming_telephony(
               scope,
               "primary-phone",
               incoming_event(),
               context.options
             )

    assert replay.call.id == claim.call.id

    {module, bindings} = Keyword.fetch!(context.options, :telephony_service_repository)
    assert {:ok, snapshot} = module.resolve(bindings, context.tenant.key, "primary-phone")
    extended = Vxpipe.Calls.TelephonyServices.reference(snapshot.service)
    assert extended.connection_type == "call_control"
    Application.put_env(:vxpipe_calls, key, false)
    assert Vxpipe.Calls.TelephonyServices.matches?(snapshot.service, extended)

    refute Vxpipe.Calls.TelephonyServices.matches?(
             %{snapshot.service | media_token_ttl_ms: 99_000},
             extended
           )

    assert {:error, _} =
             Vxpipe.Calls.TelephonyService.connection(%{
               snapshot.service
               | connection_type: "memory"
             })

    malformed =
      update_in(
        old.participants[claim.participant_ref].telephony_service,
        &Map.delete(&1, :credential_id)
      )

    assert {:error, :invalid_stored_call_plan} =
             ResolvedPlanCodec.decode(:erlang.term_to_binary(malformed))
  end

  for transport <- ["memory", "sip"] do
    test "#{transport} attempts are scoped separately and replay the original revision after an edit",
         context do
      scope = {:tenant, context.tenant.key}
      name = "primary-phone"

      assert {:ok, web} =
               Calls.claim_incoming_telephony(scope, name, incoming_event(), context.options)

      {module, bindings} = Keyword.fetch!(context.options, :telephony_service_repository)
      key = {context.tenant.key, name}
      stored = Map.fetch!(bindings, key)
      direct = struct!(stored.service, connection_type: unquote(transport))

      options = fn service ->
        context.options
        |> Keyword.put(
          :telephony_service_repository,
          {module, Map.put(bindings, key, %{stored | service: service})}
        )
        |> Keyword.put(:call_id_generator, &Vxpipe.Calls.PublicId.uuid/0)
        |> Keyword.put(:room_id_generator, &Vxpipe.Calls.PublicId.uuid/0)
      end

      event =
        struct!(incoming_event(),
          connection_type: unquote(transport),
          remote_attempt_id: incoming_event().provider_call_leg_id,
          provider_call_leg_id: nil,
          provider_event_id: nil,
          provider_call_control_id: nil,
          provider_call_session_id: nil
        )

      assert {:error, :telephony_service_mismatch} =
               Calls.claim_incoming_telephony(scope, name, event, context.options)

      assert {:ok, claim} = Calls.claim_incoming_telephony(scope, name, event, options.(direct))
      assert claim.call.id != web.call.id

      assert {:duplicate, replay} =
               Calls.claim_incoming_telephony(
                 scope,
                 name,
                 event,
                 options.(%{direct | media_token_ttl_ms: 99_000})
               )

      assert replay.call.id == claim.call.id
      assert replay.call.plan == claim.call.plan
      assert replay.provider_call_leg_id == nil

      assert {:ok, _} =
               Calls.mark_incoming_telephony_started(
                 replay,
                 "direct-room",
                 @started_at,
                 options.(direct)
               )

      assert {:duplicate, old} =
               Calls.claim_incoming_telephony(scope, name, incoming_event(), context.options)

      assert old.call.id == web.call.id
      assert Repo.aggregate(TelephonyLeg, :count) == 2
    end
  end

  test "persists the call and initial provider leg atomically and deduplicates retries",
       context do
    event = incoming_event()

    assert {:ok, claim} =
             Calls.claim_incoming_telephony(
               {:tenant, context.tenant.key},
               "primary-phone",
               event,
               context.options
             )

    assert claim.call.state == :admitting
    assert Map.get(claim.call, :incoming_from) == event.from
    assert Map.get(claim.call, :incoming_to) == event.to
    assert Repo.aggregate(Call, :count) == 1
    assert Repo.aggregate(TelephonyLeg, :count) == 1

    assert {:duplicate, duplicate} =
             Calls.claim_incoming_telephony(
               {:tenant, context.tenant.key},
               "primary-phone",
               event,
               context.options
             )

    assert duplicate.call.id == claim.call.id
    assert Map.get(duplicate.call, :incoming_from) == event.from
    assert Map.get(duplicate.call, :incoming_to) == event.to
    assert Repo.aggregate(Call, :count) == 1
    assert Repo.aggregate(TelephonyLeg, :count) == 1
  end

  test "recovery journal fences the incarnation and preserves first evidence on a retry",
       context do
    {:ok, claim} =
      Calls.claim_incoming_telephony(
        {:tenant, context.tenant.key},
        "primary-phone",
        incoming_event(),
        context.options
      )

    {:ok, claim} =
      Calls.mark_incoming_telephony_started(
        claim,
        "rinc-recovery-1",
        @started_at,
        context.options
      )

    expires = DateTime.add(@started_at, 60, :second)

    assert :ok =
             Calls.record_caller_recovery(
               claim,
               {:timed, {:announcement_requested, :agent_unavailable}, 12},
               "recovery-leg",
               expires,
               context.options
             )

    assert :ok =
             Calls.record_caller_recovery(
               claim,
               :announcement_requested,
               "recovery-leg",
               DateTime.add(expires, 10),
               context.options
             )

    assert {:error, _} =
             Calls.record_caller_recovery(
               put_in(claim.call.incarnation_id, "retired"),
               :hangup_requested,
               "hangup-leg",
               expires,
               context.options
             )

    assert :ok =
             Calls.record_caller_recovery(
               claim,
               :hangup_requested,
               "hangup-leg",
               expires,
               context.options
             )

    leg = Repo.one!(TelephonyLeg)
    assert leg.state == "active"
    assert leg.recovery["announcement_requested"]["elapsed_ms"] == 12
    refute Map.has_key?(leg.recovery["hangup_requested"], "elapsed_ms")
    assert leg.recovery["announcement_requested"]["reason"] == "agent_unavailable"
    assert leg.recovery["announcement_requested"]["deadline"] == DateTime.to_iso8601(expires)
    assert leg.recovery["hangup_requested"]["command_id"] == "hangup-leg"

    assert :ok =
             Calls.record_caller_recovery(
               claim,
               :carrier_ended,
               "hangup-leg",
               expires,
               context.options
             )

    ended = %{incoming_event() | kind: :ended, end_reason: :hangup}

    assert {:ok, ^claim, "hangup-leg", ^expires} =
             Calls.find_caller_recovery(:platform, ended, context.options)

    assert {:error, :not_found} =
             Calls.find_caller_recovery({:tenant, "BBBBBBBBBBBBBBBB"}, ended, context.options)

    assert {:error, :not_found} =
             Calls.find_caller_recovery(
               :platform,
               %{ended | provider_call_session_id: "other"},
               context.options
             )

    assert Repo.one!(TelephonyLeg).state == "ended"
  end

  for {phase, command} <- [
        {:announcement_requested, "recovery-leg"},
        {:transfer_announcement_requested, "recovery-transfer-leg"}
      ] do
    test "a restarted reconciliation lane marks an expired #{phase} unknown without owning the call",
         context do
      {:ok, claim} =
        Calls.claim_incoming_telephony(
          {:tenant, context.tenant.key},
          "primary-phone",
          incoming_event(),
          context.options
        )

      {:ok, claim} =
        Calls.mark_incoming_telephony_started(
          claim,
          "rinc-dead-owner",
          @started_at,
          context.options
        )

      deadline = DateTime.add(@started_at, 60)

      assert :ok =
               Calls.record_caller_recovery(
                 claim,
                 unquote(phase),
                 unquote(command),
                 deadline,
                 context.options
               )

      assert {:ok, 0} =
               Calls.expire_caller_recoveries(DateTime.add(deadline, -1), 10, context.options)

      assert {:ok, 1} = Calls.expire_caller_recoveries(deadline, 10, context.options)

      assert {:ok, 0} =
               Calls.expire_caller_recoveries(DateTime.add(deadline, 1), 10, context.options)

      leg = Repo.one!(TelephonyLeg)
      assert leg.recovery["carrier_unknown"]["deadline"] == DateTime.to_iso8601(deadline)
      refute Map.has_key?(leg.recovery, "hangup_requested")
      assert leg.state == "active"
      assert {:ok, current} = Calls.fetch_call(context.tenant.key, claim.call.id, context.options)
      assert is_nil(current.gateway_cleanup_completed_at)
      ended = %{incoming_event() | kind: :ended, end_reason: :hangup}

      assert {:ok, ^claim, "hangup-leg", ^deadline} =
               Calls.find_caller_recovery(:platform, ended, context.options)

      assert :ok =
               Calls.record_caller_recovery(
                 claim,
                 :carrier_ended,
                 "hangup-leg",
                 deadline,
                 context.options
               )

      assert Repo.one!(TelephonyLeg).state == "ended"
    end
  end

  test "retains a SIP caller address separately from the receiving number", context do
    event =
      incoming_event()
      |> Map.put(:from, "+15550001001")
      |> Map.put(:from_sip_uri, "sip:caller@example.com")
      |> Map.put(:caller_id_name, "Example caller")

    assert {:ok, claim} =
             Calls.claim_incoming_telephony(
               {:tenant, context.tenant.key},
               "primary-phone",
               event,
               context.options
             )

    assert {:ok, loaded} = Calls.fetch_call(context.tenant.key, claim.call.id, context.options)
    assert Map.get(loaded, :incoming_from) == "+15550001001"
    assert loaded.caller_id_number == "+15550001001"
    assert Map.get(loaded, :caller_sip_uri) == "sip:caller@example.com"
    assert Map.get(loaded, :caller_id_name) == "Example caller"
    assert Map.get(loaded, :incoming_to) == event.to
    assert loaded.plan.participants[loaded.entry_caller].connection.number == event.to
  end

  test "persists a Twilio leg without a fabricated provider session identifier", context do
    assert {:ok, claim} =
             Calls.claim_incoming_telephony(
               {:tenant, context.tenant.key},
               "primary-phone",
               twilio_incoming_event(),
               Keyword.put(
                 context.options,
                 :telephony_service_repository,
                 Vxpipe.Calls.TestTelephonyServiceRepository.repository(
                   [context.tenant],
                   "twilio"
                 )
               )
             )

    assert claim.provider_call_session_id == nil

    assert %TelephonyLeg{
             provider: "twilio",
             provider_call_session_id: nil
           } = Repo.one(TelephonyLeg)
  end

  test "rolls back a new call when an event identifier conflicts with another leg", context do
    assert {:ok, _claim} =
             Calls.claim_incoming_telephony(
               {:tenant, context.tenant.key},
               "primary-phone",
               incoming_event(),
               context.options
             )

    conflicting = %{incoming_event() | provider_call_leg_id: "call-leg-other"}

    assert {:error, :telephony_leg_conflict} =
             Calls.claim_incoming_telephony(
               {:tenant, context.tenant.key},
               "primary-phone",
               conflicting,
               Keyword.put(context.options, :call_id_generator, fn ->
                 "55555555-5555-4555-8555-555555555555"
               end)
             )

    assert Repo.aggregate(Call, :count) == 1
    assert Repo.aggregate(TelephonyLeg, :count) == 1
  end

  test "atomically projects the live incarnation onto the call and provider leg", context do
    assert {:ok, claim} =
             Calls.claim_incoming_telephony(
               {:tenant, context.tenant.key},
               "primary-phone",
               incoming_event(),
               context.options
             )

    assert {:ok, started_claim} =
             Calls.mark_incoming_telephony_started(
               claim,
               "rinc-phone-1",
               @started_at,
               context.options
             )

    assert started_claim.call.state == :running
    assert started_claim.call.incarnation_id == "rinc-phone-1"
    assert started_claim.call.started_at == @started_at

    assert %TelephonyLeg{state: "active", incarnation_id: "rinc-phone-1"} =
             Repo.one(TelephonyLeg)
  end

  test "atomically marks the call and initial leg terminal when room startup fails", context do
    assert {:ok, claim} =
             Calls.claim_incoming_telephony(
               {:tenant, context.tenant.key},
               "primary-phone",
               incoming_event(),
               context.options
             )

    assert {:ok, failed_claim} =
             Calls.mark_incoming_telephony_failed(
               claim,
               :room_start_failed,
               context.options
             )

    assert failed_claim.call.state == :failed
    assert failed_claim.call.started_at == nil
    assert failed_claim.call.ended_at == @now
    assert %TelephonyLeg{state: "ended", incarnation_id: nil} = Repo.one(TelephonyLeg)
  end

  test "an event or leg replay after its number moves cannot create a call for another tenant",
       context do
    assert {:ok, original} =
             Calls.claim_incoming_telephony(
               {:tenant, context.tenant.key},
               "primary-phone",
               incoming_event(),
               context.options
             )

    options =
      Keyword.drop(context.options, [
        :tenant_key_generator,
        :uuid_generator,
        :call_id_generator,
        :room_id_generator
      ])

    {:ok, next, _} = Administration.bootstrap_tenant("Next owner", [:admin], options)

    options =
      Keyword.put(
        options,
        :telephony_service_repository,
        Vxpipe.Calls.TestTelephonyServiceRepository.repository([context.tenant, next])
      )

    {:ok, draft} = Calls.save_flow(next.key, flow_input(), options)
    {:ok, _} = Calls.publish_flow(next.key, draft.flow_id, 1, options)

    import Ecto.Query

    Repo.update_all(
      from(r in Vxpipe.Persistence.Schema.TelephonyRoute,
        where:
          r.tenant_id ==
            ^Repo.get_by!(Vxpipe.Persistence.Schema.Tenant, key: context.tenant.key).id
      ),
      set: [published_at: nil]
    )

    for event <- [incoming_event(), %{incoming_event() | provider_event_id: "repeated-leg-event"}] do
      assert {:error, :telephony_leg_conflict} =
               Calls.claim_incoming_telephony(
                 {:tenant, next.key},
                 "primary-phone",
                 event,
                 options
               )
    end

    assert Repo.aggregate(Call, :count) == 1
    assert Repo.aggregate(TelephonyLeg, :count) == 1
    assert Repo.one(TelephonyLeg).call_id == Repo.one(Call).id
    assert Repo.one(Call).public_id == original.call.id
  end

  test "migration backfills application ownership in populated stored plans without runtime fallback",
       context do
    {:ok, claim} =
      Calls.claim_incoming_telephony(
        {:tenant, context.tenant.key},
        "primary-phone",
        incoming_event(),
        context.options
      )

    legacy = legacy_references(claim.call.plan)
    stored = Repo.one(Call)
    encoded = :erlang.term_to_binary(legacy, [:deterministic])

    Repo.update!(
      Ecto.Changeset.change(stored,
        resolved_plan: encoded,
        plan_digest: :crypto.hash(:sha256, encoded)
      )
    )

    Code.require_file(
      "../../../priv/repo/migrations/20261113122000_backfill_telnyx_application_owners.exs",
      __DIR__
    )

    migration = Vxpipe.Persistence.Repo.Migrations.BackfillTelnyxApplicationOwners
    apply(migration, :backfill, [Repo])
    migrated = Repo.one(Call)
    {:ok, plan} = Vxpipe.Persistence.ResolvedPlanCodec.decode(migrated.resolved_plan)
    assert migrated.resolved_plan != encoded
    assert migrated.plan_digest == :crypto.hash(:sha256, migrated.resolved_plan)
    assert_references(plan, context.tenant.key)
    apply(migration, :backfill, [Repo])
    assert Repo.one(Call).resolved_plan == migrated.resolved_plan
  end

  defp legacy_references(%Vxpipe.CallEngine.Telephony.ServiceReference{} = reference) do
    reference |> Map.put(:credential_name, "telnyx") |> Map.delete(:application_owner)
  end

  defp legacy_references(value) when is_map(value),
    do: Map.new(Map.to_list(value), fn {key, nested} -> {key, legacy_references(nested)} end)

  defp legacy_references(value) when is_list(value), do: Enum.map(value, &legacy_references/1)
  defp legacy_references(value), do: value

  defp assert_references(%Vxpipe.CallEngine.Telephony.ServiceReference{} = reference, tenant),
    do: assert(reference.application_owner == {:tenant, tenant})

  defp assert_references(value, tenant) when is_map(value),
    do: Enum.each(Map.to_list(value), fn {_, nested} -> assert_references(nested, tenant) end)

  defp assert_references(value, tenant) when is_list(value),
    do: Enum.each(value, &assert_references(&1, tenant))

  defp assert_references(_value, _tenant), do: :ok

  defp incoming_event do
    %Event{
      kind: :incoming,
      provider: :telnyx,
      provider_event_id: "event-incoming-1",
      provider_connection_id: "connection-1",
      provider_call_control_id: "call-control-1",
      provider_call_leg_id: "call-leg-1",
      provider_call_session_id: "call-session-1",
      occurred_at: ~U[2026-09-11 10:14:59.000000Z],
      from: "+15550001001",
      to: "+15550001000"
    }
  end

  defp twilio_incoming_event do
    %Event{
      kind: :incoming,
      provider: :twilio,
      provider_event_id: "CA00000000000000000000000000000000:incoming",
      provider_connection_id: "AC00000000000000000000000000000000",
      provider_call_control_id: "CA00000000000000000000000000000000",
      provider_call_leg_id: "CA00000000000000000000000000000000",
      provider_call_session_id: nil,
      occurred_at: ~U[2026-09-11 10:14:59.000000Z],
      from: "+15550001001",
      to: "+15550001000"
    }
  end

  defp sequence(values) do
    key = {__MODULE__, make_ref()}
    Process.put(key, values)

    fn ->
      [value | rest] = Process.get(key)
      Process.put(key, rest)
      value
    end
  end

  defp registries do
    %{
      host_tools: %{}
    }
  end

  defp flow_input do
    %{
      schema_version: "20261128.01",
      name: "Inbound phone",
      incoming_call: %{caller: "caller", handled_by: "assistant"},
      defaults: %{
        model_type: "llm",
        capabilities: %{
          speech_to_text: %{provider: "morse", model: "morse"},
          model_inference: %{provider: "fixture", model: "test"},
          text_to_speech: %{provider: "morse", model: "morse"}
        }
      },
      participants: %{
        "caller" => %{
          type: "human",
          connection: %{
            service: "primary-phone",
            mode: "receive",
            admission: "start_call",
            number: "+15550001000"
          }
        },
        "assistant" => %{
          type: "agent",
          prompt: "Help the caller.",
          first_message: %{mode: "wait_for_input"},
          tools: %{},
          transfers: []
        }
      }
    }
  end
end
