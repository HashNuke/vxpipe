defmodule Vxpipe.Persistence.SharedTelnyxRoutingTest do
  use Vxpipe.Persistence.DataCase, async: false

  alias Vxpipe.Calls

  alias Vxpipe.Calls.{
    Administration,
    InstallationOperator,
    ProviderCredentials,
    TelephonyServices
  }

  alias Vxpipe.Persistence.{
    FlowStore,
    CredentialKeyring,
    CredentialStore,
    ProviderCredentialStore,
    TelephonyServiceStore
  }

  setup do
    {:ok, keyring} = CredentialKeyring.new("scoped", %{"scoped" => :crypto.strong_rand_bytes(32)})
    context = [repo: Repo, keyring: keyring]

    options = [
      credential_repository: {CredentialStore, Repo},
      provider_credential_repository: {ProviderCredentialStore, context},
      telephony_service_repository: {TelephonyServiceStore, context},
      flow_repository: {FlowStore, Repo},
      registries: %{host_tools: %{}}
    ]

    {:ok, first, issued} =
      Administration.bootstrap_tenant("First scoped phone", [:admin, :calls], options)

    {:ok, author} = Administration.authenticate(first.key, issued.secret, :admin, options)
    {:ok, second, _} = Administration.bootstrap_tenant("Second scoped phone", [:admin], options)
    %{first: first, second: second, author: author, context: context, options: options}
  end

  test "Telnyx SIP rotation preserves the login ID and connection binding", data do
    alias Vxpipe.Calls.SIPCredentials
    tenant = data.first.key
    {:ok, service} = register_sip(tenant, data.options, "tenant-api")

    {:ok, id} =
      SIPCredentials.put(tenant, service.name, "demoSupport", "fixture-password", data.options)

    key = :crypto.strong_rand_bytes(32)
    {:ok, ring} = CredentialKeyring.new("next", Map.put(data.context[:keyring].keys, "next", key))
    {:ok, final} = CredentialKeyring.new("next", %{"next" => key})

    opts =
      Keyword.put(
        data.options,
        :telephony_service_repository,
        {TelephonyServiceStore, [repo: Repo, keyring: final]}
      )

    assert {:ok, %{processed: 1}} =
             ProviderCredentialStore.reencrypt([repo: Repo, keyring: ring], 1)

    opts =
      Keyword.put(
        opts,
        :provider_credential_repository,
        {ProviderCredentialStore, [repo: Repo, keyring: final]}
      )

    assert {:ok, 1} = Vxpipe.Persistence.SIPReencryption.run([repo: Repo, keyring: ring], 1)

    assert {:ok, %{username: "demoSupport", password: "fixture-password"}} =
             SIPCredentials.fetch(tenant, service.name, id, opts)
  end

  test "service telnyx inherits connection settings without registering a named application",
       data do
    {:ok, _} = credential(:platform, 1, data.options)
    :ok = TelephonyServices.configure_platform_application("shared-app", data.options)
    source = put_in(source(), [:participants, "caller", :connection, :service], "telnyx")

    assert {:ok, draft} =
             Calls.save_authorized_flow(
               InstallationOperator.authority(),
               data.first.key,
               source,
               data.options
             )

    assert draft.validation_errors == []

    assert {:ok, _published} =
             Calls.publish_authorized_flow(
               InstallationOperator.authority(),
               data.first.key,
               draft.flow_id,
               draft.revision,
               data.options
             )

    assert {:ok, route} =
             TelephonyServices.fetch_telnyx_route(
               :platform,
               "shared-app",
               "+15550001000",
               data.options
             )

    assert route.name == "telnyx"
    assert route.tenant_key == data.first.key
    assert {:ok, resolved} = TelephonyServices.resolve(data.first.key, "telnyx", data.options)
    assert resolved.service.provider_connection_id == "shared-app"
    assert resolved.service.application_owner == :platform
    assert resolved.service.id == route.id
    assert {:ok, again} = TelephonyServices.resolve(data.first.key, "telnyx", data.options)
    assert again.service.id == route.id
  end

  test "inheritance never bypasses missing settings or tenant credential overrides", data do
    assert {:error, :provider_credential_unavailable} =
             TelephonyServices.resolve(data.first.key, "telnyx", data.options)

    {:ok, _} = credential(:platform, 1, data.options)
    :ok = TelephonyServices.configure_platform_application("shared-app", data.options)
    {:ok, _} = credential(data.first.key, 2, data.options)

    assert {:error, :provider_credential_unavailable} =
             TelephonyServices.resolve(data.first.key, "telnyx", data.options)

    assert {:error, :telephony_service_not_found} =
             TelephonyServiceStore.fetch(data.context, data.first.key, "telnyx")
  end

  test "shared application routing selects the published tenant by called number", data do
    {:ok, _} = credential(:platform, 1, data.options)
    :ok = TelephonyServices.configure_platform_application("shared-app", data.options)

    for {tenant, number} <- [{data.first, "+15550001000"}, {data.second, "+15550002000"}] do
      {:ok, service} =
        TelephonyServices.register(
          tenant.key,
          Map.put(application(tenant.key), "provider_connection_id", nil),
          data.options
        )

      publish(data, tenant.key, number)

      assert {:ok, selected} =
               TelephonyServices.fetch_telnyx_route(:platform, "shared-app", number, data.options)

      assert selected.id == service.id
      assert selected.tenant_key == tenant.key
      assert selected.name == "support"
      assert selected.credential_id == nil
      assert selected.public_key == nil

      assert {:ok, ^selected} =
               TelephonyServices.fetch_telnyx_route(
                 {:tenant, tenant.key},
                 "shared-app",
                 number,
                 data.options
               )
    end

    assert {:error, :telephony_service_not_found} =
             TelephonyServices.fetch_telnyx_route(
               {:tenant, data.first.key},
               "shared-app",
               "+15550002000",
               data.options
             )

    assert {:error, :telephony_service_not_found} =
             TelephonyServices.fetch_telnyx_route(
               :platform,
               "shared-app",
               "+15550009999",
               data.options
             )

    assert {:error, :telephony_service_not_found} =
             TelephonyServices.fetch_telnyx_route(
               :platform,
               "different-app",
               "+15550001000",
               data.options
             )
  end

  test "dedicated applications still use published routes and reject ambiguous data", data do
    {:ok, _} = credential(:platform, 1, data.options)

    {:ok, _} =
      TelephonyServices.register(data.first.key, application(data.first.key), data.options)

    app = "application-#{data.first.key}"

    {:ok, draft} =
      Calls.save_authorized_flow(
        InstallationOperator.authority(),
        data.first.key,
        source(),
        data.options
      )

    assert {:error, :telephony_service_not_found} =
             TelephonyServices.fetch_telnyx_route(
               :platform,
               app,
               "+15550001000",
               data.options
             )

    force_publish(draft)

    assert {:ok, selected} =
             TelephonyServices.fetch_telnyx_route(:platform, app, "+15550001000", data.options)

    assert selected.tenant_key == data.first.key

    {:ok, duplicate} =
      Calls.save_authorized_flow(
        InstallationOperator.authority(),
        data.first.key,
        source(),
        data.options
      )

    force_publish(duplicate)

    assert {:error, :telephony_service_not_found} =
             TelephonyServices.fetch_telnyx_route(
               :platform,
               app,
               "+15550001000",
               data.options
             )
  end

  test "publishing rejects another tenant's number on the shared application", data do
    {:ok, _} = credential(:platform, 1, data.options)
    :ok = TelephonyServices.configure_platform_application("shared-app", data.options)

    for tenant <- [data.first, data.second] do
      {:ok, _} =
        TelephonyServices.register(
          tenant.key,
          Map.put(application(tenant.key), "provider_connection_id", nil),
          data.options
        )
    end

    publish(data, data.first.key, "+15550001000")

    {:ok, draft} =
      Calls.save_authorized_flow(
        InstallationOperator.authority(),
        data.second.key,
        source(),
        data.options
      )

    assert {:error, :phone_number_in_use} =
             Calls.publish_authorized_flow(
               InstallationOperator.authority(),
               data.second.key,
               draft.flow_id,
               draft.revision,
               data.options
             )
  end

  test "resetting an application rejects a published shared-number conflict", data do
    {:ok, _} = credential(:platform, 1, data.options)
    :ok = TelephonyServices.configure_platform_application("shared-app", data.options)

    {:ok, _} =
      TelephonyServices.register(
        data.first.key,
        Map.put(application(data.first.key), "provider_connection_id", nil),
        data.options
      )

    {:ok, second} =
      TelephonyServices.register(data.second.key, application(data.second.key), data.options)

    publish(data, data.first.key, "+15550001000")
    publish(data, data.second.key, "+15550001000")

    assert {:error, :phone_number_in_use} =
             TelephonyServiceStore.update_application(
               data.context,
               data.second.key,
               second.id,
               %{"provider_connection_id" => nil}
             )

    assert {:ok, unchanged} = TelephonyServices.fetch(data.second.key, "support", data.options)
    assert unchanged.provider_connection_id == second.provider_connection_id
  end

  test "platform and dedicated application IDs cannot overlap in either write direction", data do
    {:ok, _} = credential(:platform, 1, data.options)
    :ok = TelephonyServices.configure_platform_application("shared-app", data.options)

    assert {:error, :telephony_service_conflict} =
             TelephonyServices.register(
               data.first.key,
               Map.put(application(data.first.key), "provider_connection_id", "shared-app"),
               data.options
             )

    {:ok, own} =
      TelephonyServices.register(data.first.key, application(data.first.key), data.options)

    assert {:error, :telephony_service_conflict} =
             TelephonyServices.configure_platform_application(
               own.provider_connection_id,
               data.options
             )

    assert {:ok, "shared-app"} = TelephonyServices.platform_application(data.options)
  end

  test "the Flow login must belong to this exact tenant Telnyx connection", data do
    alias Vxpipe.Calls.SIPCredentials
    tenant = data.first.key
    options = data.options
    authority = InstallationOperator.authority()
    {:ok, _} = credential(:platform, 1, options)
    :ok = TelephonyServices.configure_platform_application("shared-app", options)
    {:ok, service} = register_sip(tenant, options, "tenant-api")
    {:ok, platform} = TelephonyServices.resolve(tenant, "telnyx", options)
    assert platform.service.application_owner == :platform
    {:ok, sibling} = register_sip(tenant, options, "alternate-api", "alternate")

    {:ok, sibling_id} =
      SIPCredentials.put(tenant, sibling.name, "anotherLogin", "another-password", options)

    {:ok, other} = register_sip(data.second.key, options)

    assert {:ok, id} =
             SIPCredentials.put(tenant, service.name, "demoSupport", "fixture-password", options)

    {:ok, second_id} =
      SIPCredentials.put(data.second.key, other.name, "otherUser", "different-password", options)

    assert {:ok, %{sip_credential_id: ^id} = public} =
             TelephonyServices.fetch(tenant, service.name, options)

    refute :erlang.term_to_binary(public) =~ "fixture-password"

    assert {:ok, %{username: "demoSupport", password: "fixture-password"}} =
             SIPCredentials.fetch(tenant, service.name, id, options)

    assert {:error, _} = SIPCredentials.fetch(data.second.key, other.name, id, options)

    assert {:error, _} =
             SIPCredentials.put(data.second.key, "telnyx", "danger", "fixture-password", options)

    valid = put_in(source(), [:participants, "caller", :connection, :sip_credential_id], id)

    for wrong <- [
          put_in(valid, [:participants, "caller", :connection, :sip_credential_id], sibling_id),
          put_in(valid, [:participants, "caller", :connection, :service], "telnyx"),
          put_in(valid, [:participants, "caller", :connection, :sip_credential_id], second_id),
          source()
        ] do
      assert {:error, %{code: :provider_credential_unavailable}} =
               Calls.save_authorized_flow(authority, tenant, wrong, options)
    end

    assert {:ok, draft} = Calls.save_authorized_flow(authority, tenant, valid, options)

    assert {:ok, ^id} =
             SIPCredentials.put(tenant, service.name, "demoSupport", "rotated-password", options)

    assert {:ok, %{password: "rotated-password"}} =
             SIPCredentials.fetch(tenant, service.name, id, options)

    assert :ok = SIPCredentials.revoke(tenant, service.name, id, options)
    assert {:error, _} = SIPCredentials.fetch(tenant, service.name, id, options)

    assert {:error, _} =
             Calls.publish_authorized_flow(
               authority,
               tenant,
               draft.flow_id,
               draft.revision,
               options
             )

    assert {:ok, replacement} =
             SIPCredentials.put(tenant, service.name, "replacement", "fresh-password", options)

    refute replacement == id
    assert {:error, _} = SIPCredentials.fetch(tenant, service.name, id, options)

    assert {:error, _} =
             Calls.publish_authorized_flow(
               authority,
               tenant,
               draft.flow_id,
               draft.revision,
               options
             )

    fresh = put_in(valid, [:participants, "caller", :connection, :sip_credential_id], replacement)
    assert {:ok, _} = Calls.save_authorized_flow(authority, tenant, fresh, options)
  end

  test "a saved SIP service admits only its published tenant and replays the original call",
       data do
    alias Vxpipe.CallEngine.Telephony.Event
    alias Vxpipe.Persistence.CallStore

    tenant = data.first.key
    options = Keyword.put(data.options, :call_repository, {CallStore, Repo})
    {:ok, service} = register_sip(tenant, options)
    flow = put_in(source(), [:participants, "caller", :connection, :connection_type], "sip")
    authority = InstallationOperator.authority()
    {:ok, draft} = Calls.save_authorized_flow(authority, tenant, flow, options)
    assert draft.validation_errors == []

    assert {:ok, _} =
             Calls.publish_authorized_flow(
               authority,
               tenant,
               draft.flow_id,
               draft.revision,
               options
             )

    event = %Event{
      kind: :incoming,
      provider: :telnyx,
      connection_type: "sip",
      provider_connection_id: service.provider_connection_id,
      remote_attempt_id: "sip-attempt",
      provider_call_control_id: nil,
      occurred_at: DateTime.utc_now(),
      occurred_at_provenance: :locally_measured,
      from: "+15550001001",
      to: "+15550001000"
    }

    {:ok, _} = register_sip(data.second.key, options)
    publish(data, data.second.key, "+15550002000")

    assert {:error, :route_unavailable} =
             Calls.claim_incoming_telephony({:tenant, data.second.key}, "support", event, options)

    assert {:error, :telephony_service_mismatch} =
             Calls.claim_incoming_telephony(
               {:tenant, tenant},
               "support",
               %{event | provider_connection_id: "another-trunk"},
               options
             )

    assert {:ok, claim} =
             Calls.claim_incoming_telephony({:tenant, tenant}, "support", event, options)

    caller = Map.fetch!(claim.call.plan.participants, claim.participant_ref)
    assert caller.connection.connection_type == "sip"
    assert caller.telephony_service.connection_type == "sip"
    assert claim.call.tenant_key == tenant

    assert {:duplicate, replay} =
             Calls.claim_incoming_telephony({:tenant, tenant}, "support", event, options)

    assert replay.call.id == claim.call.id

    assert {:error, :telephony_leg_not_found} =
             Calls.bind_call_admission(
               %{claim | remote_attempt_id: "stale-attempt"},
               "sip-room",
               options
             )

    assert {:ok, :admit, :new, bound} =
             Calls.bind_managed_call_admission(claim, "sip-room", options)

    assert bound.call.incarnation_id == "sip-room"
    assert {:ok, :admit, _} = Calls.bind_call_admission(claim, "sip-room", options)

    assert {:ok, _} =
             Calls.mark_incoming_telephony_started(bound, "sip-room", DateTime.utc_now(), options)

    binding = %{
      tenant_key: tenant,
      call_id: bound.call.id,
      room_id: bound.call.room_id,
      incarnation_id: "sip-room"
    }

    assert {:error, :call_incarnation_mismatch} =
             Calls.complete_call_cleanup(
               %{binding | incarnation_id: "stale"},
               DateTime.utc_now(),
               options
             )

    leg = Repo.get_by!(Vxpipe.Persistence.Schema.TelephonyLeg, remote_attempt_id: "sip-attempt")
    assert leg.state == "active"
    assert {:ok, _} = Calls.complete_call_cleanup(binding, DateTime.utc_now(), options)
    assert Repo.reload!(leg).state == "ended"

    assert {:duplicate, after_cleanup} =
             Calls.claim_incoming_telephony({:tenant, tenant}, "support", event, options)

    assert after_cleanup.call.id == claim.call.id
  end

  defp register_sip(tenant, options, api \\ "telnyx", name \\ "support") do
    {:ok, tenant_key} =
      ProviderCredentials.provision(
        tenant,
        "telnyx",
        api,
        "api_key",
        %{"api_key" => "synthetic-scoped-key", "public_key" => public_key(2)},
        options
      )

    sip =
      application(tenant)
      |> Map.delete("credential_name")
      |> Map.merge(%{
        "name" => name,
        "ingress_key" => "phone-#{tenant}-#{name}",
        "provider_connection_id" => "application-#{tenant}-#{name}",
        "credential_id" => tenant_key.id,
        "public_key" => public_key(2),
        "connection_type" => "sip",
        "outbound_number" => "+15550001000"
      })

    TelephonyServices.register(tenant, sip, options)
  end

  for first <- [:sip, :web] do
    test "an active #{first} number cannot also be published on the other transport", data do
      {:ok, _} = credential(:platform, 1, data.options)
      {:ok, _} = register_sip(data.first.key, data.options)

      {:ok, _} =
        TelephonyServices.register(data.second.key, application(data.second.key), data.options)

      [first, second] =
        if unquote(first) == :sip,
          do: [data.first.key, data.second.key],
          else: [data.second.key, data.first.key]

      publish(data, first, "+15550001000")
      authority = InstallationOperator.authority()
      {:ok, draft} = Calls.save_authorized_flow(authority, second, source(), data.options)

      assert {:error, :phone_number_in_use} =
               Calls.publish_authorized_flow(
                 authority,
                 second,
                 draft.flow_id,
                 draft.revision,
                 data.options
               )
    end
  end

  defp publish(data, tenant, number) do
    source = put_in(source(), [:participants, "caller", :connection, :number], number)

    {:ok, draft} =
      Calls.save_authorized_flow(
        InstallationOperator.authority(),
        tenant,
        source,
        data.options
      )

    {:ok, published} =
      Calls.publish_authorized_flow(
        InstallationOperator.authority(),
        tenant,
        draft.flow_id,
        draft.revision,
        data.options
      )

    published
  end

  # Simulate pre-guard data so ingress proves its own ambiguity boundary.
  defp force_publish(draft) do
    import Ecto.Query
    alias Vxpipe.Persistence.Schema.{Flow, FlowRevision, TelephonyRoute}

    revision =
      Repo.get_by!(FlowRevision, flow_id: draft.flow_id, revision: draft.revision)

    now = DateTime.utc_now()

    Repo.update_all(from(s in Flow, where: s.id == ^draft.flow_id),
      set: [published_revision_id: revision.id, published_at: now]
    )

    Repo.update_all(from(r in TelephonyRoute, where: r.flow_revision_id == ^revision.id),
      set: [published_at: now]
    )
  end

  defp credential(owner, marker, options),
    do:
      ProviderCredentials.provision(
        owner,
        "telnyx",
        "telnyx",
        "api_key",
        %{"api_key" => "synthetic-scoped-key", "public_key" => public_key(marker)},
        options
      )

  defp public_key(marker), do: Base.encode64(:binary.copy(<<marker>>, 32))

  defp application(tenant),
    do: %{
      "name" => "support",
      "ingress_key" => "phone-#{tenant}",
      "provider" => "telnyx",
      "provider_connection_id" => "application-#{tenant}",
      "credential_name" => "telnyx"
    }

  defp source do
    %{
      schema_version: "20261128.01",
      name: "Scoped phone caller",
      incoming_call: %{caller: "caller", handled_by: "assistant"},
      wait_sounds: nil,
      defaults: %{
        model_type: "llm",
        capabilities: %{
          speech_to_text: %{provider: "morse", model: "morse"},
          model_inference: %{provider: "fixture", model: "local"},
          text_to_speech: %{provider: "morse", model: "morse"}
        }
      },
      participants: %{
        "caller" => %{
          type: "human",
          connection: %{
            service: "support",
            mode: "receive",
            number: "+15550001000",
            admission: "start_call"
          }
        },
        "assistant" => %{
          type: "agent",
          prompt: "Help the caller.",
          tools: %{},
          first_message: %{mode: "wait_for_input"}
        }
      }
    }
  end
end
