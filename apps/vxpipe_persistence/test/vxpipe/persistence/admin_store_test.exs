defmodule Vxpipe.Persistence.AdminStoreTest do
  use Vxpipe.Persistence.DataCase, async: false

  import Ecto.Query

  alias Vxpipe.Calls.{
    Administration,
    Flows,
    InstallationOperator,
    ProviderCredentials,
    TelephonyServices
  }

  alias Vxpipe.Persistence.{
    AdminStore,
    CredentialKeyring,
    CredentialStore,
    FlowStore,
    ProviderCredentialStore,
    Repo,
    TelephonyServiceStore
  }

  alias Vxpipe.Persistence.Schema.{
    Call,
    Flow,
    CallDetailsPublication,
    FlowRevision,
    ProviderCredential,
    Tenant
  }

  alias Vxpipe.Persistence.TestUnavailableAdminRepo

  test "lists tenants in a deterministic bounded page with a total" do
    existing_total = Repo.aggregate(Tenant, :count)

    for {name, key} <- [
          {"Oldest", "AAAAAAAAAAAAAAAA"},
          {"Middle", "BBBBBBBBBBBBBBBB"},
          {"Newest", "CCCCCCCCCCCCCCCC"}
        ] do
      assert {:ok, _tenant, _issued} =
               Administration.bootstrap_tenant(name, [:admin],
                 credential_repository: {CredentialStore, Repo},
                 tenant_key_generator: fn -> key end
               )
    end

    assert {:ok, {ordered, total}} = AdminStore.list_tenants(Repo, existing_total + 3, 0)

    assert total == existing_total + 3
    assert Enum.map(Enum.take(ordered, 3), & &1.name) == ["Newest", "Middle", "Oldest"]

    assert {:ok, page} =
             Vxpipe.Calls.list_operator_tenants(InstallationOperator.authority(),
               page: 2,
               limit: 2,
               admin_repository: {AdminStore, Repo}
             )

    assert page.page == 2
    assert page.page_size == 2
    assert page.total == existing_total + 3
    assert page.total_pages == div(existing_total + 4, 2)
    assert page.tenants == Enum.slice(ordered, 2, 2)

    assert {:ok, {[], ^total}} = AdminStore.list_tenants(Repo, 2, total + 1)
  end

  test "scoped tenant pages count and paginate only assigned tenants" do
    insert_tenant("ZZZZZZZZZZZZZZZA", "Assigned A")
    insert_tenant("ZZZZZZZZZZZZZZZB", "Hidden")
    insert_tenant("ZZZZZZZZZZZZZZZC", "Assigned C")

    scope = {:keys, ["ZZZZZZZZZZZZZZZA", "ZZZZZZZZZZZZZZZC"]}
    assert {:ok, {first, 2}} = AdminStore.list_tenants_scoped(Repo, scope, 1, 0)
    assert length(first) == 1
    assert hd(first).name in ["Assigned A", "Assigned C"]
    assert {:ok, {second, 2}} = AdminStore.list_tenants_scoped(Repo, scope, 1, 1)
    assert length(second) == 1
    refute hd(first).key == hd(second).key
    assert {:ok, {[], 0}} = AdminStore.list_tenants_scoped(Repo, {:keys, []}, 1, 0)
  end

  test "translates an unavailable repository into the port error contract" do
    assert {:error, :repository_unavailable} =
             AdminStore.list_tenants(TestUnavailableAdminRepo, 25, 0)

    assert {:error, :repository_unavailable} =
             AdminStore.list_flows(TestUnavailableAdminRepo, "AAAAAAAAAAAAAAAA", 25, 0)

    assert {:error, :repository_unavailable} =
             AdminStore.list_calls(TestUnavailableAdminRepo, "AAAAAAAAAAAAAAAA", nil, 25, 0)

    assert {:error, :repository_unavailable} =
             AdminStore.list_services(TestUnavailableAdminRepo, "AAAAAAAAAAAAAAAA")
  end

  test "lists stable metadata-only credentials and telephony registrations for one tenant" do
    tenant = insert_tenant("AAAAAAAAAAAAAAAA", "Example tenant")
    other = insert_tenant("BBBBBBBBBBBBBBBB", "Other tenant")
    {:ok, keyring} = CredentialKeyring.new("v1", %{"v1" => :crypto.strong_rand_bytes(32)})
    context = [repo: Repo, keyring: keyring]

    options = [
      provider_credential_repository: {ProviderCredentialStore, context},
      telephony_service_repository: {TelephonyServiceStore, context}
    ]

    assert {:ok, google} =
             ProviderCredentials.provision(
               tenant.key,
               "google",
               "primary",
               "api_key",
               %{"api_key" => "google-private-value"},
               options
             )

    assert {:ok, telnyx} =
             ProviderCredentials.provision(
               tenant.key,
               "telnyx",
               "voice",
               "api_key",
               %{"api_key" => "telnyx-private-value"},
               options
             )

    validated_at = ~U[2026-09-18 04:00:00Z]
    google_id = google.id

    from(credential in ProviderCredential, where: credential.public_id == ^google_id)
    |> Repo.update_all(set: [last_validated_at: validated_at])

    assert {:ok, _foreign} =
             ProviderCredentials.provision(
               other.key,
               "deepgram",
               "foreign",
               "api_key",
               %{"api_key" => "foreign-private-value"},
               options
             )

    assert {:ok, service} =
             TelephonyServices.register(
               tenant.key,
               %{
                 "name" => "support",
                 "ingress_key" => "support-ingress",
                 "provider" => "telnyx",
                 "provider_connection_id" => "connection-primary",
                 "credential_id" => telnyx.id,
                 "public_key" => Base.encode64(:crypto.strong_rand_bytes(32)),
                 "outbound_number" => "+14155550100"
               },
               options
             )

    assert {:ok, {listed_tenant, credentials, services, false}} =
             AdminStore.list_services(Repo, tenant.key)

    assert listed_tenant.key == tenant.key

    assert Enum.map(credentials, &{&1.provider, &1.name}) == [
             {"google", "primary"},
             {"telnyx", "voice"}
           ]

    assert Enum.map(services, &{&1.provider, &1.name}) == [{"telnyx", "support"}]
    assert List.first(credentials).id == google.id
    assert List.first(credentials).secret_hints == %{"api_key" => "alue"}
    assert DateTime.compare(List.first(credentials).last_validated_at, validated_at) == :eq
    assert List.first(services).id == service.id

    rendered = inspect({credentials, services})
    refute rendered =~ "google-private-value"
    refute rendered =~ "telnyx-private-value"
    refute rendered =~ "foreign-private-value"

    assert {:error, :tenant_not_found} =
             AdminStore.list_services(Repo, "CCCCCCCCCCCCCCCC")
  end

  test "lists scoped platform service names with ownership and no secrets" do
    tenant = insert_tenant("AAAAAAAAAAAAAAAA", "Example tenant")
    {:ok, keyring} = CredentialKeyring.new("v1", %{"v1" => :crypto.strong_rand_bytes(32)})
    context = [repo: Repo, keyring: keyring]

    options = [
      provider_credential_repository: {ProviderCredentialStore, context},
      telephony_service_repository: {TelephonyServiceStore, context}
    ]

    platform_public = Base.encode64(:crypto.strong_rand_bytes(32))

    assert {:ok, _platform} =
             ProviderCredentials.provision(
               :platform,
               "telnyx",
               "telnyx",
               "api_key",
               %{"api_key" => "platform-private-value", "public_key" => platform_public},
               options
             )

    assert {:ok, service} =
             TelephonyServices.register(
               tenant.key,
               %{
                 "name" => "support",
                 "ingress_key" => "support-ingress",
                 "provider" => "telnyx",
                 "provider_connection_id" => "application-support",
                 "credential_name" => "telnyx"
               },
               options
             )

    assert {:ok, {listed, credentials, services, false}} =
             AdminStore.list_services(Repo, tenant.key)

    assert listed.key == tenant.key
    assert credentials == []

    assert Enum.any?(services, fn entry ->
             entry.name == "support" and entry.credential_owner == :platform and
               entry.credential_name == "telnyx" and entry.tenant_key == tenant.key
           end)

    assert List.first(Enum.filter(services, &(&1.name == "support"))).id == service.id

    rendered = inspect({credentials, services})
    refute rendered =~ "platform-private-value"
    refute rendered =~ platform_public

    tenant_public = Base.encode64(:crypto.strong_rand_bytes(32))

    assert {:ok, _own} =
             ProviderCredentials.provision(
               tenant.key,
               "telnyx",
               "telnyx",
               "api_key",
               %{"api_key" => "tenant-private-value", "public_key" => tenant_public},
               options
             )

    assert {:ok, {_listed2, _credentials2, services2, false}} =
             AdminStore.list_services(Repo, tenant.key)

    assert Enum.any?(services2, fn entry ->
             entry.name == "support" and entry.credential_owner == {:tenant, tenant.key}
           end)

    rendered2 = inspect(services2)
    refute rendered2 =~ "tenant-private-value"
    refute rendered2 =~ tenant_public
  end

  test "lists scoped platform applications with ownership and no secrets" do
    tenant = insert_tenant("AAAAAAAAAAAAAAAA", "Example tenant")
    {:ok, keyring} = CredentialKeyring.new("v1", %{"v1" => :crypto.strong_rand_bytes(32)})
    context = [repo: Repo, keyring: keyring]

    options = [
      provider_credential_repository: {ProviderCredentialStore, context},
      telephony_service_repository: {TelephonyServiceStore, context}
    ]

    platform_public = Base.encode64(:crypto.strong_rand_bytes(32))

    assert {:ok, _platform} =
             ProviderCredentials.provision(
               :platform,
               "telnyx",
               "telnyx",
               "api_key",
               %{"api_key" => "platform-private-value", "public_key" => platform_public},
               options
             )

    assert {:ok, service} =
             TelephonyServices.register(
               tenant.key,
               %{
                 "name" => "support-app",
                 "ingress_key" => "support-app-ingress",
                 "provider" => "telnyx",
                 "provider_connection_id" => "application-support-app",
                 "credential_name" => "telnyx"
               },
               options
             )

    assert {:ok, {listed, applications, [], false}} =
             AdminStore.list_telephony_applications(Repo, tenant.key)

    assert listed.key == tenant.key

    assert Enum.any?(applications, fn entry ->
             entry.name == "support-app" and entry.credential_owner == :platform and
               entry.credential_name == "telnyx" and entry.tenant_key == tenant.key
           end)

    assert List.first(Enum.filter(applications, &(&1.name == "support-app"))).id == service.id

    rendered = inspect(applications)
    refute rendered =~ "platform-private-value"
    refute rendered =~ platform_public
    refute rendered =~ "support-app-ingress"

    tenant_public = Base.encode64(:crypto.strong_rand_bytes(32))

    assert {:ok, _own} =
             ProviderCredentials.provision(
               tenant.key,
               "telnyx",
               "telnyx",
               "api_key",
               %{"api_key" => "tenant-private-value", "public_key" => tenant_public},
               options
             )

    assert {:ok, {_listed2, applications2, [], false}} =
             AdminStore.list_telephony_applications(Repo, tenant.key)

    assert Enum.any?(applications2, fn entry ->
             entry.name == "support-app" and entry.credential_owner == {:tenant, tenant.key}
           end)

    rendered2 = inspect(applications2)
    refute rendered2 =~ "tenant-private-value"
    refute rendered2 =~ tenant_public
  end

  test "returns a bounded and explicitly partial service inventory" do
    tenant = insert_tenant("AAAAAAAAAAAAAAAA", "Example tenant")
    {:ok, keyring} = CredentialKeyring.new("v1", %{"v1" => :crypto.strong_rand_bytes(32)})

    options = [
      provider_credential_repository: {ProviderCredentialStore, [repo: Repo, keyring: keyring]}
    ]

    for number <- 1..101 do
      name = "credential-#{String.pad_leading(Integer.to_string(number), 3, "0")}"

      assert {:ok, _metadata} =
               ProviderCredentials.provision(
                 tenant.key,
                 "google",
                 name,
                 "api_key",
                 %{"api_key" => "private-value"},
                 options
               )
    end

    assert {:ok, {listed_tenant, credentials, [], true}} =
             AdminStore.list_services(Repo, tenant.key)

    assert listed_tenant.key == tenant.key
    assert length(credentials) == 100
    assert List.first(credentials).name == "credential-001"
    assert List.last(credentials).name == "credential-100"
  end

  test "truncated service inventory stays coherent when a legacy credential falls beyond the page" do
    tenant = insert_tenant("AAAAAAAAAAAAAAAA", "Example tenant")
    {:ok, keyring} = CredentialKeyring.new("v1", %{"v1" => :crypto.strong_rand_bytes(32)})
    context = [repo: Repo, keyring: keyring]

    options = [
      provider_credential_repository: {ProviderCredentialStore, context},
      telephony_service_repository: {TelephonyServiceStore, context}
    ]

    assert {:ok, _platform} =
             ProviderCredentials.provision(
               :platform,
               "telnyx",
               "telnyx",
               "api_key",
               %{
                 "api_key" => "platform-private-value",
                 "public_key" => Base.encode64(:crypto.strong_rand_bytes(32))
               },
               options
             )

    for number <- 1..100 do
      name = "credential-#{String.pad_leading(Integer.to_string(number), 3, "0")}"

      assert {:ok, _metadata} =
               ProviderCredentials.provision(
                 tenant.key,
                 "google",
                 name,
                 "api_key",
                 %{"api_key" => "private-value"},
                 options
               )
    end

    assert {:ok, hidden_credential} =
             ProviderCredentials.provision(
               tenant.key,
               "telnyx",
               "voice",
               "api_key",
               %{"api_key" => "telnyx-private-value"},
               options
             )

    assert {:ok, _scoped} =
             TelephonyServices.register(
               tenant.key,
               %{
                 "name" => "support",
                 "ingress_key" => "support-ingress",
                 "provider" => "telnyx",
                 "provider_connection_id" => "application-support",
                 "credential_name" => "telnyx"
               },
               options
             )

    assert {:ok, _legacy} =
             TelephonyServices.register(
               tenant.key,
               %{
                 "name" => "legacy-voice",
                 "ingress_key" => "legacy-ingress",
                 "provider" => "telnyx",
                 "provider_connection_id" => "connection-legacy",
                 "credential_id" => hidden_credential.id,
                 "public_key" => Base.encode64(:crypto.strong_rand_bytes(32)),
                 "outbound_number" => "+14155550100"
               },
               options
             )

    assert {:ok, {listed_tenant, credentials, services, true}} =
             AdminStore.list_services(Repo, tenant.key)

    assert listed_tenant.key == tenant.key
    assert length(credentials) == 100

    credential_ids = MapSet.new(credentials, & &1.id)

    assert Enum.any?(services, &(&1.name == "support"))
    refute Enum.any?(services, &(&1.name == "legacy-voice"))

    assert Enum.all?(services, fn
             %{credential_id: nil} -> true
             %{credential_owner: :platform} -> true
             %{credential_id: id} -> MapSet.member?(credential_ids, id)
           end)

    assert {:ok, directory} =
             Vxpipe.Calls.list_operator_services(
               InstallationOperator.authority(),
               tenant.key,
               admin_repository: {AdminStore, Repo}
             )

    assert directory.truncated == true
    assert Enum.any?(directory.telephony_services, &(&1.name == "support"))
    refute Enum.any?(directory.telephony_services, &(&1.name == "legacy-voice"))
  end

  test "lists one tenant's flows with latest and published versions and call totals" do
    options = [
      credential_repository: {CredentialStore, Repo},
      flow_repository: {FlowStore, Repo},
      tenant_key_generator: fn -> "AAAAAAAAAAAAAAAA" end,
      api_key_generator: fn -> "vxp_test-secret-value" end,
      uuid_generator:
        sequence([
          "11111111-1111-4111-8111-111111111111",
          "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa",
          "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb",
          "cccccccc-cccc-4ccc-8ccc-cccccccccccc"
        ]),
      registries: %{host_tools: %{}}
    ]

    assert {:ok, tenant, _issued} =
             Administration.bootstrap_tenant("Example tenant", [:admin], options)

    options =
      Keyword.put(
        options,
        :telephony_service_repository,
        Vxpipe.Calls.TestTelephonyServiceRepository.repository([tenant])
      )

    assert {:ok, first} = Flows.save(tenant.key, flow_input("First name"), options)
    assert {:ok, _published} = Flows.publish(tenant.key, first.flow_id, 1, options)

    assert {:ok, second} =
             Flows.save(
               tenant.key,
               flow_input("Current name"),
               Keyword.put(options, :flow_id, first.flow_id)
             )

    flow = Repo.get_by!(Flow, id: first.flow_id)
    revision = Repo.get_by!(FlowRevision, flow_id: flow.id, revision: 2)

    Repo.insert!(
      Call.changeset(%Call{}, %{
        public_id: "22222222-2222-4222-8222-222222222222",
        participant_routes: %{},
        entry_caller: "caller",
        entry_receiver: "assistant",
        initial_variables: %{},
        resolved_plan: :erlang.term_to_binary(%{}),
        plan_digest: :crypto.strong_rand_bytes(32),
        state: :prepared,
        room_id: "33333333-3333-4333-8333-333333333333",
        created_at: ~U[2026-09-17 04:00:00Z],
        tenant_id: flow.tenant_id,
        flow_revision_id: revision.id
      })
    )

    assert {:ok, {listed_tenant, [summary], 1}} =
             AdminStore.list_flows(Repo, tenant.key, 25, 0)

    assert listed_tenant.key == tenant.key
    assert listed_tenant.name == "Example tenant"
    assert summary.id == first.flow_id
    assert summary.name == "Current name"
    assert summary.latest_revision == second.revision
    assert summary.published_revision == 1
    assert summary.call_count == 1
    assert summary.updated_at == second.inserted_at

    assert {:ok, {^listed_tenant, [], 1}} =
             AdminStore.list_flows(Repo, tenant.key, 25, 25)

    assert {:error, :tenant_not_found} =
             AdminStore.list_flows(Repo, "BBBBBBBBBBBBBBBB", 25, 0)
  end

  test "an inbound SIP caller retains its direction without exposing the address as a phone number" do
    tenant = insert_tenant("DIRECTORYAAAAAAA", "Reception")
    revision = tenant |> insert_flow() |> insert_revision(1, "Reception")
    call = insert_call(tenant, revision, Ecto.UUID.generate(), :running, ~U[2026-03-08 10:00:00Z])
    call |> Ecto.Changeset.change(incoming_from: "sip:reception@example.test") |> Repo.update!()

    assert {:ok, {_tenant, _flows, false, [row], 1}} =
             AdminStore.list_calls(Repo, tenant.key, nil, 25, 0)

    assert row.direction == :incoming
    assert row.phone_number == nil
  end

  test "recent calls are bounded and scoped with stable ties and no flow catalog" do
    tenant = insert_tenant("AAAAAAAAAAAAAAAA", "Dashboard")
    other = insert_tenant("BBBBBBBBBBBBBBBB", "Hidden")
    revision = tenant |> insert_flow() |> insert_revision(1, "Dashboard call")
    foreign = other |> insert_flow() |> insert_revision(1, "Hidden call")

    calls =
      for number <- 1..7 do
        id = "00000000-0000-4000-8000-#{String.pad_leading(to_string(number), 12, "0")}"
        insert_call(tenant, revision, id, :running, ~U[2026-10-13 00:00:00Z])
      end

    insert_call(
      other,
      foreign,
      "11111111-1111-4111-8111-111111111111",
      :running,
      ~U[2026-10-14 00:00:00Z]
    )

    assert {:ok, recent} = AdminStore.recent_calls(Repo, tenant.key, 5)

    assert Enum.map(recent, & &1.id) ==
             calls |> Enum.map(& &1.public_id) |> Enum.reverse() |> Enum.take(5)

    assert Enum.all?(recent, &(&1.flow_name == "Dashboard call"))
    assert {:ok, []} = AdminStore.recent_calls(Repo, "CCCCCCCCCCCCCCCC", 5)
  end

  test "lists tenant calls across immutable flow revisions with exact filtering" do
    tenant = insert_tenant("AAAAAAAAAAAAAAAA", "Example tenant")
    other_tenant = insert_tenant("BBBBBBBBBBBBBBBB", "Other tenant")

    flow = insert_flow(tenant)
    old_revision = insert_revision(flow, 1, "Original delivery name")
    current_revision = insert_revision(flow, 2, "Delivery rescheduling")
    other_flow = insert_flow(tenant)
    reminder_revision = insert_revision(other_flow, 1, "Appointment reminders")
    foreign_flow = insert_flow(other_tenant)
    foreign_revision = insert_revision(foreign_flow, 1, "Foreign flow")

    older =
      insert_call(
        tenant,
        old_revision,
        "11111111-1111-4111-8111-111111111111",
        :ended,
        ~U[2026-09-17 03:00:00Z]
      )

    newer =
      insert_call(
        tenant,
        current_revision,
        "22222222-2222-4222-8222-222222222222",
        :running,
        ~U[2026-09-17 04:00:00Z]
      )

    reminder =
      insert_call(
        tenant,
        reminder_revision,
        "33333333-3333-4333-8333-333333333333",
        :failed,
        ~U[2026-09-17 02:00:00Z]
      )

    _foreign =
      insert_call(
        other_tenant,
        foreign_revision,
        "44444444-4444-4444-8444-444444444444",
        :ended,
        ~U[2026-09-17 05:00:00Z]
      )

    attach_publication(older, :complete, "complete-publication")
    attach_publication(reminder, :incomplete, "incomplete-publication")

    assert {:ok, {listed_tenant, flows, false, calls, 2}} =
             AdminStore.list_calls(Repo, tenant.key, Integer.to_string(flow.id), 25, 0)

    assert listed_tenant.key == tenant.key

    assert Enum.map(flows, &{&1.id, &1.name}) == [
             {Integer.to_string(other_flow.id), "Appointment reminders"},
             {Integer.to_string(flow.id), "Delivery rescheduling"}
           ]

    assert Enum.map(calls, & &1.id) == [newer.public_id, older.public_id]
    assert Enum.map(calls, & &1.flow_revision) == [2, 1]

    assert Enum.map(calls, & &1.flow_name) == [
             "Delivery rescheduling",
             "Original delivery name"
           ]

    assert Enum.map(calls, & &1.archive_state) == [:unconfirmed, :complete]

    assert {:ok, {^listed_tenant, selected_call}} =
             AdminStore.fetch_call_context(Repo, tenant.key, newer.public_id)

    assert selected_call.id == newer.public_id
    assert selected_call.flow_name == "Delivery rescheduling"
    assert selected_call.flow_revision == 2

    assert {:error, :call_not_found} =
             AdminStore.fetch_call_context(
               Repo,
               tenant.key,
               "44444444-4444-4444-8444-444444444444"
             )

    assert {:ok, {^listed_tenant, _flows, false, all_calls, 3}} =
             AdminStore.list_calls(Repo, tenant.key, nil, 25, 0)

    assert Enum.map(all_calls, & &1.id) == [newer.public_id, older.public_id, reminder.public_id]
    assert List.last(all_calls).archive_state == :incomplete

    assert {:ok, {^listed_tenant, _flows, false, [], 3}} =
             AdminStore.list_calls(Repo, tenant.key, nil, 25, 25)

    assert {:error, :flow_not_found} =
             AdminStore.list_calls(
               Repo,
               tenant.key,
               Integer.to_string(foreign_flow.id),
               25,
               0
             )

    assert {:error, :tenant_not_found} =
             AdminStore.list_calls(Repo, "CCCCCCCCCCCCCCCC", nil, 25, 0)
  end

  test "projects call direction and remote number from persisted call sources" do
    tenant = insert_tenant("AAAAAAAAAAAAAAAA", "Example tenant")
    revision = tenant |> insert_flow() |> insert_revision(1, "Delivery rescheduling")

    web_revision =
      tenant
      |> insert_flow()
      |> insert_revision(1, "Web intake", %{
        "direction" => "incoming",
        "entry_caller" => "caller",
        "participants" => %{
          "caller" => %{"connection" => %{"service" => "web"}}
        }
      })

    outgoing =
      insert_call(
        tenant,
        revision,
        "11111111-1111-4111-8111-111111111111",
        :running,
        ~U[2026-09-17 04:00:00Z],
        %{to_number: "+15550001002", from_number: "+15550009999"}
      )

    incoming =
      insert_call(
        tenant,
        revision,
        "22222222-2222-4222-8222-222222222222",
        :running,
        ~U[2026-09-17 03:00:00Z],
        %{
          incoming_from: "+15550001001",
          incoming_to: "+15550009999",
          caller_id_number: "+15550001001"
        }
      )

    sip_incoming =
      insert_call(
        tenant,
        revision,
        "33333333-3333-4333-8333-333333333333",
        :ended,
        ~U[2026-09-17 02:00:00Z],
        %{incoming_from: "sip:caller@example.com", incoming_to: "+15550009999"}
      )

    web =
      insert_call(
        tenant,
        web_revision,
        "44444444-4444-4444-8444-444444444444",
        :ended,
        ~U[2026-09-17 01:00:00Z],
        %{}
      )

    legacy =
      insert_call(
        tenant,
        revision,
        "55555555-5555-4555-8555-555555555555",
        :ended,
        ~U[2026-09-17 00:00:00Z],
        %{resolved_plan: <<0, 1, 2, 3>>}
      )

    assert {:ok, {_tenant, _flows, false, calls, 5}} =
             AdminStore.list_calls(Repo, tenant.key, nil, 25, 0)

    by_id = Map.new(calls, &{&1.id, &1})

    assert %{direction: :outgoing, phone_number: "+15550001002"} =
             by_id[outgoing.public_id]

    assert %{direction: :incoming, phone_number: "+15550001001"} =
             by_id[incoming.public_id]

    assert %{direction: :incoming, phone_number: nil} =
             by_id[sip_incoming.public_id]

    assert %{direction: :web, phone_number: nil} = by_id[web.public_id]
    assert %{direction: :unknown, phone_number: nil} = by_id[legacy.public_id]

    assert {:ok, recent} = AdminStore.recent_calls(Repo, tenant.key, 5)
    assert %{direction: :outgoing, phone_number: "+15550001002"} = hd(recent)

    assert {:ok, {_tenant, context}} =
             AdminStore.fetch_call_context(Repo, tenant.key, incoming.public_id)

    assert %{direction: :incoming, phone_number: "+15550001001"} = context
  end

  test "falls back to pinned revision entry service and hides unvalidated numbers" do
    tenant = insert_tenant("BBBBBBBBBBBBBBBB", "Revision fallback")

    outgoing_revision =
      tenant
      |> insert_flow()
      |> insert_revision(1, "Dialer", %{
        "direction" => "outgoing",
        "entry_caller" => "caller",
        "participants" => %{
          "caller" => %{"connection" => %{"service" => "telnyx"}}
        }
      })

    incoming_revision =
      tenant
      |> insert_flow()
      |> insert_revision(1, "Hotline", %{
        "direction" => "incoming",
        "entry_caller" => "caller",
        "participants" => %{
          "caller" => %{"connection" => %{"service" => "telnyx"}}
        }
      })

    outgoing_fallback =
      insert_call(
        tenant,
        outgoing_revision,
        "66666666-6666-4666-8666-666666666666",
        :ended,
        ~U[2026-09-17 05:00:00Z],
        %{}
      )

    incoming_fallback =
      insert_call(
        tenant,
        incoming_revision,
        "77777777-7777-4777-8777-777777777777",
        :ended,
        ~U[2026-09-17 04:30:00Z],
        %{}
      )

    assert {:ok, {_tenant, _flows, false, calls, 2}} =
             AdminStore.list_calls(Repo, tenant.key, nil, 25, 0)

    by_id = Map.new(calls, &{&1.id, &1})

    assert %{direction: :outgoing, phone_number: nil} = by_id[outgoing_fallback.public_id]
    assert %{direction: :incoming, phone_number: nil} = by_id[incoming_fallback.public_id]
  end

  test "bounds flow filter options and reports truncation without breaking a deep link" do
    tenant = insert_tenant("AAAAAAAAAAAAAAAA", "Example tenant")

    specs =
      for number <- 1..101 do
        flow = insert_flow(tenant)
        insert_revision(flow, 1, "Flow #{number}")
        flow
      end

    selected_id = specs |> Enum.at(98) |> Map.fetch!(:id) |> Integer.to_string()

    assert {:ok, {_tenant, flows, true, [], 0}} =
             AdminStore.list_calls(Repo, tenant.key, nil, 25, 0)

    assert length(flows) == 100
    refute Enum.any?(flows, &(&1.id == selected_id))

    assert {:ok, {_tenant, selected_flows, true, [], 0}} =
             AdminStore.list_calls(Repo, tenant.key, selected_id, 25, 0)

    assert Enum.any?(selected_flows, &(&1.id == selected_id))
  end

  test "searches all tenant flows by literal name or ID before paging" do
    tenant = insert_tenant("AAAAAAAAAAAAAAAA", "Example tenant")
    foreign = insert_tenant("BBBBBBBBBBBBBBBB", "Other tenant")

    specs =
      for number <- 1..105 do
        spec = insert_flow(tenant)
        insert_revision(spec, 1, "Intake #{number}")
        spec
      end

    last_id = specs |> List.last() |> Map.fetch!(:id) |> Integer.to_string()

    spec = insert_flow(foreign)
    insert_revision(spec, 1, "Intake 105")

    assert {:ok, {[%{id: ^last_id}], false}} =
             AdminStore.search_flows(Repo, tenant.key, "intake 105", 25, 0)

    assert {:ok, {rows, true}} = AdminStore.search_flows(Repo, tenant.key, "intake", 25, 0)
    assert length(rows) == 25

    assert {:ok, {last, false}} =
             AdminStore.search_flows(Repo, tenant.key, "intake", 25, 100)

    assert length(last) == 5
    assert {:ok, {[], false}} = AdminStore.search_flows(Repo, tenant.key, "%", 25, 0)

    assert {:ok, {[%{id: ^last_id}], false}} =
             AdminStore.search_flows(Repo, tenant.key, last_id, 25, 0)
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

  defp flow_input(name) do
    %{
      schema_version: "20261128.01",
      name: name,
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
          connection: %{service: "web", mode: "receive", admission: "start_call"}
        },
        "assistant" => %{
          type: "agent",
          prompt: "Help the caller.",
          tools: %{},
          transfers: []
        }
      }
    }
  end

  defp insert_tenant(key, name) do
    %Tenant{}
    |> Tenant.changeset(%{key: key, name: name})
    |> Repo.insert!()
  end

  defp insert_flow(tenant) do
    %Flow{}
    |> Flow.changeset(%{tenant_id: tenant.id})
    |> Repo.insert!()
  end

  defp insert_revision(flow, revision, name, compiled_metadata \\ %{}) do
    %FlowRevision{}
    |> FlowRevision.changeset(%{
      flow_id: flow.id,
      revision: revision,
      schema_version: "20260915.01",
      flow_definition: %{"name" => name},
      source_digest: String.duplicate(Integer.to_string(revision), 64),
      compiled_metadata: compiled_metadata,
      validation_errors: []
    })
    |> Repo.insert!()
  end

  defp insert_call(tenant, revision, public_id, state, created_at, extra \\ %{}) do
    ended_at = if state in [:ended, :failed], do: DateTime.add(created_at, 60, :second)
    started_at = if state in [:running, :ended], do: DateTime.add(created_at, 1, :second)
    terminal_reason = if state == :failed, do: :session_start_failed

    %Call{}
    |> Call.changeset(
      Map.merge(
        %{
          public_id: public_id,
          participant_routes: %{},
          entry_caller: "caller",
          entry_receiver: "assistant",
          initial_variables: %{},
          resolved_plan: :erlang.term_to_binary(%{}),
          plan_digest: :crypto.strong_rand_bytes(32),
          state: state,
          room_id: Ecto.UUID.generate(),
          created_at: created_at,
          started_at: started_at,
          ended_at: ended_at,
          terminal_reason: terminal_reason,
          tenant_id: tenant.id,
          flow_revision_id: revision.id
        },
        extra
      )
    )
    |> Repo.insert!()
  end

  defp attach_publication(call, completeness, public_id) do
    publication =
      %CallDetailsPublication{
        public_id: public_id,
        schema_version: "20260912.01",
        source_digest: :crypto.strong_rand_bytes(32),
        recorded_at: call.created_at,
        filename: "#{public_id}.json",
        completeness: completeness,
        checksum: :crypto.strong_rand_bytes(32),
        contents: "{}",
        status: :published,
        object_key: "calls/#{call.public_id}/#{public_id}.json",
        object_reference: %{"etag" => public_id},
        published_at: DateTime.add(call.created_at, 120, :second),
        call_id: call.id
      }
      |> Repo.insert!()

    call
    |> Call.latest_details_publication_changeset(publication.id)
    |> Repo.update!()
  end
end
