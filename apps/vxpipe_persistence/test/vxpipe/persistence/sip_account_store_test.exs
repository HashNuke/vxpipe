defmodule Vxpipe.Persistence.SIPAccountStoreTest do
  use Vxpipe.Persistence.DataCase, async: false

  alias Vxpipe.CallEngine.Telephony.{Event, OutboundLegRequestResolver}
  alias Vxpipe.Calls
  alias Vxpipe.Calls.{Administration, SIPAccounts, TelephonyServices}

  alias Vxpipe.Persistence.{
    AdminStore,
    CallStore,
    FlowStore,
    ProviderCredentialStore,
    TestTelephonyAdmissionFixture
  }

  alias Vxpipe.Persistence.{CredentialKeyring, CredentialStore, Repo, TelephonyServiceStore}

  setup do
    {:ok, keyring} =
      CredentialKeyring.new("current", %{"current" => :crypto.strong_rand_bytes(32)})

    options = [
      call_repository: {CallStore, Repo},
      flow_repository: {FlowStore, Repo},
      registries: %{host_tools: %{}},
      provider_credential_repository: {ProviderCredentialStore, [repo: Repo, keyring: keyring]},
      credential_repository: {CredentialStore, Repo},
      telephony_service_repository: {TelephonyServiceStore, [repo: Repo, keyring: keyring]},
      sip_server_allowed?: fn server, port -> server == "pbx.example.test" and port == 5061 end
    ]

    {:ok, first, _} = Administration.bootstrap_tenant("First PBX", [:calls], options)
    {:ok, second, _} = Administration.bootstrap_tenant("Second PBX", [:calls], options)

    attrs = %{
      "name" => "Library",
      "server" => "pbx.example.test",
      "port" => 5061,
      "username" => "library-user",
      "auth" => "auth-user",
      "extension" => "2001",
      "password" => "test-only-private-marker"
    }

    %{tenant: first.key, other: second.key, options: options, attrs: attrs}
  end

  test "PBX batch rotation preserves registration revision and can be retried", c do
    {:ok, account} = SIPAccounts.save(c.tenant, c.attrs, c.options)
    {:ok, original} = SIPAccounts.resolve(c.tenant, account.id, c.options)
    {store, ctx} = c.options[:telephony_service_repository]
    key = :crypto.strong_rand_bytes(32)
    {:ok, ring} = CredentialKeyring.new("next", Map.put(ctx[:keyring].keys, "next", key))
    {:ok, final} = CredentialKeyring.new("next", %{"next" => key})

    opts =
      Keyword.put(c.options, :telephony_service_repository, {store, [repo: Repo, keyring: final]})

    assert {:error, _} = Vxpipe.Persistence.SIPReencryption.run([repo: Repo, keyring: final], 1)
    assert {:ok, 1} = Vxpipe.Persistence.SIPReencryption.run([repo: Repo, keyring: ring], 1)
    assert {:ok, 0} = Vxpipe.Persistence.SIPReencryption.run([repo: Repo, keyring: final], 1)
    assert {:ok, ^original} = SIPAccounts.resolve(c.tenant, account.id, opts)
  end

  test "tenant ownership and a private encrypted login survive rotations without changing IDs",
       c do
    assert {:ok, account} = SIPAccounts.save(c.tenant, c.attrs, c.options)
    assert account.name == "Library"
    assert account.flows == 0
    assert account.version == 1
    assert account.service == "asterisk_" <> account.id
    refute Map.has_key?(account, :password)
    assert {:ok, [^account]} = SIPAccounts.list(c.tenant, c.options)
    assert {:ok, []} = SIPAccounts.list(c.other, c.options)
    assert {:ok, [public]} = SIPAccounts.active(c.options)
    refute Map.has_key?(public, :password)
    assert public.tenant_key == c.tenant
    assert public.credential_revision == 1
    assert {:error, :sip_account_not_found} = SIPAccounts.resolve(c.other, account.id, c.options)
    assert {:ok, private} = SIPAccounts.resolve(c.tenant, account.id, c.options)
    assert private.password == c.attrs["password"]
    refute inspect(private) =~ "private-marker"
    [[ciphertext]] = Repo.query!("select ciphertext from sip_accounts").rows
    refute String.contains?(ciphertext, c.attrs["password"])

    edit =
      Map.merge(c.attrs, %{
        "id" => account.id,
        "version" => 1,
        "name" => "Renamed",
        "password" => ""
      })

    assert {:ok, renamed} = SIPAccounts.save(c.tenant, edit, c.options)
    assert renamed.id == account.id and renamed.version == 2
    assert {:ok, retained} = SIPAccounts.resolve(c.tenant, account.id, c.options)
    assert retained.password == private.password
    assert retained.credential_revision == private.credential_revision
    assert {:error, :sip_account_conflict} = SIPAccounts.save(c.tenant, edit, c.options)

    assert {:ok, updated} =
             SIPAccounts.save(
               c.tenant,
               %{edit | "version" => 2, "password" => "replacement-marker"},
               c.options
             )

    assert {:ok, replacement} = SIPAccounts.resolve(c.tenant, updated.id, c.options)
    assert replacement.password == "replacement-marker"
    assert replacement.credential_revision == private.credential_revision + 1

    assert {:error, :sip_account_not_found} =
             SIPAccounts.remove(c.other, updated.id, 3, c.options)

    assert {:error, :sip_account_conflict} =
             SIPAccounts.remove(c.tenant, updated.id, 1, c.options)

    assert :ok = SIPAccounts.remove(c.tenant, updated.id, 3, c.options)
    assert {:error, :sip_account_not_found} = SIPAccounts.resolve(c.tenant, updated.id, c.options)
  end

  test "duplicate PBX logins conflict but a dial string is independent of registration", c do
    assert {:ok, _} = SIPAccounts.save(c.tenant, c.attrs, c.options)

    for tenant <- [c.tenant, c.other] do
      assert {:error, :sip_account_unavailable} =
               SIPAccounts.save(tenant, %{c.attrs | "name" => "Duplicate"}, c.options)
    end

    assert {:ok, _} =
             SIPAccounts.save(c.other, %{c.attrs | "username" => "other-user"}, c.options)
  end

  test "only an account's tenant can resolve its secret-free phone service", c do
    {:ok, account} = SIPAccounts.save(c.tenant, c.attrs, c.options)
    assert {:ok, resolved} = TelephonyServices.resolve(c.tenant, account.service, c.options)
    assert resolved.service.provider == "asterisk"
    assert resolved.service.provider_connection_id == account.id
    assert resolved.service.sip_credential_id == account.id
    assert resolved.service.outbound_number == nil
    assert resolved.credential.payload == %{}
    refute :erlang.term_to_binary(resolved) =~ c.attrs["password"]
    assert {:error, _} = TelephonyServices.resolve(c.other, account.service, c.options)
  end

  test "an account is assigned at publication and protected while in use", c do
    {:ok, account} = SIPAccounts.save(c.tenant, c.attrs, c.options)
    assert {:ok, draft} = Calls.save_flow(c.tenant, source(account, []), c.options)
    assert {:ok, [%{flows: 1}]} = SIPAccounts.list(c.tenant, c.options)
    assert {:error, :sip_account_in_use} = SIPAccounts.remove(c.tenant, account.id, 1, c.options)
    assert {:error, :route_unavailable} = incoming(c, account)
    assert {:ok, _} = Calls.publish_flow(c.tenant, draft.flow_id, 1, c.options)

    assert {:ok, other} =
             Calls.save_flow(c.tenant, %{source(account, []) | name: "Other"}, c.options)

    assert {:error, :phone_number_in_use} =
             Calls.publish_flow(c.tenant, other.flow_id, 1, c.options)

    assert {:error, _} = incoming(%{c | tenant: c.other}, account)
    {:ok, second} = SIPAccounts.save(c.other, %{c.attrs | "username" => "other-user"}, c.options)
    publish(%{c | tenant: c.other}, second)
    assert {:ok, claim} = incoming(%{c | tenant: c.other}, second)
    assert claim.call.tenant_key == c.other
    assert {:error, _} = incoming(c, account, %{provider_connection_id: second.id})
  end

  test "automatic primary and backup cannot ring the PBX account itself", c do
    {:ok, account} = SIPAccounts.save(c.tenant, c.attrs, c.options)
    base = source(account, [])
    staff = base.participants["staff"]
    backup = put_in(staff.connection.number, "1003")

    flow =
      base
      |> Map.put(:incoming_call, %{
        caller: "caller",
        handled_by: "staff",
        phone_handler: %{fallback: "backup"}
      })
      |> put_in([:participants, "backup"], backup)
      |> update_in([:participants], &Map.delete(&1, "assistant"))

    for key <- ["staff", "backup"] do
      loop = put_in(flow.participants[key].connection.number, "2001")
      assert {:ok, draft} = Calls.save_flow(c.tenant, loop, c.options)

      assert [
               %{
                 "code" => "phone_entry_loop",
                 "details" => %{"path" => ["participants", ^key, "connection", "number"]}
               }
             ] =
               draft.validation_errors

      assert {:error, {:flow_not_publishable, _}} =
               Calls.publish_flow(c.tenant, draft.flow_id, 1, c.options)
    end

    primary_only = put_in(flow.incoming_call.phone_handler, %{})
    assert {:ok, draft} = Calls.save_flow(c.tenant, primary_only, c.options)
    assert draft.validation_errors == []

    change = fn version, extension ->
      edit =
        Map.merge(c.attrs, %{
          "id" => account.id,
          "version" => version,
          "extension" => extension,
          "password" => ""
        })

      assert {:ok, _} = SIPAccounts.save(c.tenant, edit, c.options)
    end

    change.(1, "1001")

    assert {:error, {:flow_not_publishable, [%{"code" => "phone_entry_loop"}]}} =
             Calls.publish_flow(c.tenant, draft.flow_id, 1, c.options)

    change.(2, "2001")
    assert {:ok, _} = Calls.publish_flow(c.tenant, draft.flow_id, 1, c.options)
    change.(3, "1001")
    assert {:error, %{code: :phone_entry_loop}} = incoming(c, account)
  end

  test "authenticated account routes independently of headers, pins revision and binds human transfer",
       c do
    {:ok, account} = SIPAccounts.save(c.tenant, c.attrs, c.options)
    publish(c, account)
    assert {:ok, claim} = incoming(c, account)
    assert claim.call.flow_revision == 1
    assert claim.call.incoming_to == "2001"
    assert claim.call.caller_sip_uri == nil
    assert claim.call.caller_id_name == nil
    assert {:duplicate, _} = incoming(c, account)
    plan = claim.call.plan

    assert {:ok, request} =
             OutboundLegRequestResolver.resolve(
               plan,
               Map.fetch!(plan.participants, "staff"),
               "instance"
             )

    assert request.from == account.id
    assert request.to == "1001"
    assert request.service_id == account.service

    assert {:ok, _} =
             Calls.mark_incoming_telephony_started(
               claim,
               "instance",
               DateTime.utc_now(),
               c.options
             )

    assert {:ok, _} =
             SIPAccounts.save(
               c.tenant,
               Map.merge(c.attrs, %{
                 "id" => account.id,
                 "version" => 1,
                 "name" => "Renamed",
                 "password" => ""
               }),
               c.options
             )

    assert {:ok, [summary]} = AdminStore.recent_calls(Repo, c.tenant, 10)
    assert summary.local_account_name == "Library"
    assert summary.local_extension == "2001"
    assert summary.phone_number == "1001"
    refute inspect(summary) =~ "private"
  end

  test "a validated outside caller routed by the PBX keeps its E.164 identity", c do
    {:ok, account} = SIPAccounts.save(c.tenant, c.attrs, c.options)
    publish(c, account)
    assert {:ok, claim} = incoming(c, account, %{from: "+15550001234"})
    assert claim.call.incoming_from == "+15550001234"
    assert {:ok, [%{phone_number: "+15550001234"}]} = AdminStore.recent_calls(Repo, c.tenant, 10)
  end

  test "a deleted account cannot be saved as a new draft or republished from history", c do
    {:ok, account} = SIPAccounts.save(c.tenant, c.attrs, c.options)
    {:ok, draft} = Calls.save_flow(c.tenant, source(account, []), c.options)
    opts = Keyword.merge(c.options, flow_id: draft.flow_id, base_revision: 1)

    assert {:ok, _} =
             Calls.save_flow(
               c.tenant,
               TestTelephonyAdmissionFixture.source()
               |> put_in([:participants, "caller", :connection], %{
                 service: "web",
                 mode: "receive",
                 admission: "start_call"
               }),
               opts
             )

    assert :ok = SIPAccounts.remove(c.tenant, account.id, account.version, c.options)
    assert {:error, _} = Calls.save_flow(c.tenant, source(account, []), c.options)
    assert {:error, _} = Calls.publish_flow(c.tenant, draft.flow_id, 1, c.options)
  end

  test "withheld identity and a missing local extension do not disclose the login", c do
    {:ok, account} = SIPAccounts.save(c.tenant, Map.delete(c.attrs, "extension"), c.options)
    publish(c, account)
    assert {:ok, claim} = incoming(c, account, %{from: "sip:private@elsewhere"})
    assert claim.call.incoming_from == "anonymous"
    assert {:ok, [summary]} = AdminStore.recent_calls(Repo, c.tenant, 10)
    assert summary.phone_number == nil
    assert summary.local_extension == nil
    refute inspect(summary) =~ "private"
  end

  test "a referenced account cannot change the PBX login under an existing route", c do
    {:ok, first} = SIPAccounts.save(c.tenant, c.attrs, c.options)

    {:ok, next} =
      SIPAccounts.save(
        c.tenant,
        %{c.attrs | "name" => "Other", "username" => "other-user"},
        c.options
      )

    {:ok, draft} = Calls.save_flow(c.tenant, source(first, []), c.options)

    edit =
      Map.merge(c.attrs, %{
        "id" => first.id,
        "version" => first.version,
        "username" => "replacement"
      })

    assert {:error, :sip_account_in_use} = SIPAccounts.save(c.tenant, edit, c.options)
    assert {:ok, _} = Calls.publish_flow(c.tenant, draft.flow_id, 1, c.options)
    assert {:ok, claim} = incoming(c, first)

    assert {:ok, _} =
             Calls.mark_incoming_telephony_started(claim, "active", DateTime.utc_now(), c.options)

    options = Keyword.merge(c.options, flow_id: draft.flow_id, base_revision: 1)
    assert {:ok, _} = Calls.save_flow(c.tenant, source(next, []), options)
    assert {:error, :sip_account_in_use} = SIPAccounts.save(c.tenant, edit, c.options)

    assert {:error, :sip_account_in_use} =
             SIPAccounts.remove(c.tenant, first.id, first.version, c.options)

    assert {:ok, _} = Calls.publish_flow(c.tenant, draft.flow_id, 2, c.options)
    assert {:error, :route_unavailable} = incoming(c, first)
    assert {:ok, _} = SIPAccounts.save(c.tenant, edit, c.options)
    assert {:ok, updated} = TelephonyServices.resolve(c.tenant, first.service, c.options)
    reference = Map.fetch!(claim.call.plan.participants, "staff").telephony_service
    refute TelephonyServices.matches?(updated.service, reference)
    assert :ok = SIPAccounts.remove(c.tenant, first.id, 2, c.options)
    assert {:ok, active} = Calls.fetch_call(c.tenant, claim.call.id, c.options)
    assert active.flow_revision == 1
    assert {:ok, incoming} = incoming(c, next)
    assert incoming.call.flow_revision == 2
  end

  test "a password cannot be silently reused with a different login or host", c do
    {:ok, account} = SIPAccounts.save(c.tenant, c.attrs, c.options)
    edit = Map.merge(c.attrs, %{"id" => account.id, "version" => 1, "password" => ""})
    opts = Keyword.put(c.options, :sip_server_allowed?, fn _, _ -> true end)

    for change <- [
          %{"server" => "other.example.test"},
          %{"port" => 5062},
          %{"auth" => "other-auth"},
          %{"username" => "other-login"}
        ] do
      assert {:error, :invalid_sip_account} =
               SIPAccounts.save(c.tenant, Map.merge(edit, change), opts)
    end
  end

  test "tampering with an encrypted login leaves metadata visible and prevents activation", c do
    {:ok, account} = SIPAccounts.save(c.tenant, c.attrs, c.options)
    Repo.query!("UPDATE sip_accounts SET username = 'changed-login'")

    assert {:error, :provider_credential_unreadable} =
             SIPAccounts.resolve(c.tenant, account.id, c.options)

    assert {:error, :provider_credential_unavailable} =
             TelephonyServices.resolve(c.tenant, account.service, c.options)

    assert {:ok, [_]} = SIPAccounts.list(c.tenant, c.options)
    assert :ok = SIPAccounts.remove(c.tenant, account.id, account.version, c.options)
  end

  defp publish(c, account) do
    assert {:ok, draft} = Calls.save_flow(c.tenant, source(account, ["staff"]), c.options)
    assert {:ok, _} = Calls.publish_flow(c.tenant, draft.flow_id, 1, c.options)
  end

  defp source(account, targets) do
    identity = %{service: account.service, connection_type: "sip", sip_credential_id: account.id}
    inbound = Map.merge(identity, %{mode: "receive", admission: "start_call"})
    transfer = Map.merge(identity, %{mode: "dial", admission: "transfer", number: "1001"})

    TestTelephonyAdmissionFixture.source()
    |> put_in([:participants, "caller", :connection], inbound)
    |> put_in([:participants, "assistant", :transfers], targets)
    |> put_in([:participants, "staff"], %{type: "human", connection: transfer})
  end

  defp incoming(c, account, override \\ %{}) do
    event = %Event{
      kind: :incoming,
      provider: :asterisk,
      provider_call_control_id: nil,
      provider_connection_id: account.id,
      connection_type: "sip",
      remote_attempt_id: "attempt",
      occurred_at: DateTime.utc_now(),
      from: "1001",
      to: "untrusted-target",
      from_sip_uri: "sip:private@elsewhere",
      caller_id_name: "private-name"
    }

    Calls.claim_incoming_telephony(
      {:tenant, c.tenant},
      account.service,
      struct!(event, override),
      c.options
    )
  end
end
