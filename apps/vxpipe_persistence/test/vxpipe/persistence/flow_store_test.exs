defmodule Vxpipe.Persistence.FlowStoreTest do
  use Vxpipe.Persistence.DataCase, async: false

  alias Vxpipe.Calls.{Administration, Flows}
  alias Vxpipe.Persistence.{CredentialStore, FlowStore, Repo}
  alias Vxpipe.Persistence.Schema.{FlowRevision, ParticipantRoute, TelephonyRoute}

  @tenant_key "AAAAAAAAAAAAAAAA"
  @key_id "11111111-1111-4111-8111-111111111111"

  setup do
    options = [
      credential_repository: {CredentialStore, Repo},
      flow_repository: {FlowStore, Repo},
      tenant_key_generator: fn -> @tenant_key end,
      uuid_generator:
        sequence([
          @key_id,
          "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa",
          "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb",
          "cccccccc-cccc-4ccc-8ccc-cccccccccccc"
        ]),
      api_key_generator: fn -> "vxp_test-secret-value" end,
      registries: registries()
    ]

    assert {:ok, tenant, _issued} =
             Administration.bootstrap_tenant("Example tenant", [:admin], options)

    options =
      Keyword.put(
        options,
        :telephony_service_repository,
        Vxpipe.Calls.TestTelephonyServiceRepository.repository([tenant])
      )

    [tenant: tenant, options: options]
  end

  test "only the last draft or publication releasing a URL starts its grace period", %{
    tenant: tenant,
    options: options
  } do
    alias Vxpipe.Persistence.Schema.DataDestination
    alias Vxpipe.Persistence.Test.DataRequestRegistration
    ctx = Vxpipe.Persistence.TenantWebhookKeys.configured(Repo)
    pin = DataRequestRegistration.destination(ctx, tenant.key)
    other = DataRequestRegistration.tenant("Other")
    foreign = DataRequestRegistration.destination(ctx, other.key)
    marker = fn registration -> Repo.get!(DataDestination, registration.id).retired_at end
    source = webhook_flow_input(pin.url)
    opts = Keyword.put(options, :uuid_generator, &Ecto.UUID.generate/0)
    assert {:ok, first} = Flows.save(tenant.key, source, opts)
    assert {:ok, second} = Flows.save(tenant.key, source, opts)
    edit = Keyword.put(opts, :flow_id, first.flow_id)
    assert {:ok, _} = Flows.save(tenant.key, flow_input(), edit)
    assert is_nil(marker.(pin))

    assert {:ok, _} =
             FlowStore.publish_revision(Repo, tenant.key, second.flow_id, 1, DateTime.utc_now())

    assert {:ok, _} =
             Flows.save(tenant.key, flow_input(), Keyword.put(opts, :flow_id, second.flow_id))

    assert is_nil(marker.(pin))

    assert {:ok, _} =
             FlowStore.publish_revision(Repo, tenant.key, second.flow_id, 2, DateTime.utc_now())

    assert %DateTime{} = retired = marker.(pin)
    assert is_nil(marker.(foreign))
    assert {:ok, _} = Flows.save(tenant.key, flow_input(), edit)
    assert retired == marker.(pin)
    assert {:ok, _} = Flows.save(tenant.key, source, edit)
    assert is_nil(marker.(pin))
    assert :ok = Vxpipe.Persistence.DataDestinationCleanup.sweep(Repo, DateTime.add(retired, 600))
    assert is_nil(Repo.get!(DataDestination, pin.id).disabled_at)

    assert {:ok, _} = Flows.save(tenant.key, flow_input(), edit)
    assert %DateTime{} = marker.(pin)

    assert {:ok, _} =
             FlowStore.publish_revision(Repo, tenant.key, second.flow_id, 1, DateTime.utc_now())

    assert is_nil(marker.(pin))
  end

  test "draft saves do not advance publication versions and unchanged publication preserves live routes",
       %{tenant: tenant, options: options} do
    assert {:ok, first} = Flows.save(tenant.key, flow_input(), options)

    edit_options =
      options
      |> Keyword.put(:flow_id, first.flow_id)
      |> Keyword.put(:uuid_generator, &Ecto.UUID.generate/0)

    assert {:ok, second} =
             Flows.save(tenant.key, Map.put(flow_input(), :name, "Ready"), edit_options)

    assert {:ok, third} = Flows.save(tenant.key, second.flow_definition, edit_options)
    assert third.publication.version == nil
    assert third.publication.history == []

    assert {:ok, live} =
             Flows.publish(tenant.key, third.flow_id, third.revision, options)

    assert live.publication.version == 1
    assert live.publication.revision == third.revision
    refute live.publication.unpublished_changes
    assert [event] = live.publication.history
    assert event.version == 1

    assert {:ok, changed} =
             Flows.save(tenant.key, Map.put(third.flow_definition, "name", "Changed"), edit_options)

    assert changed.publication.version == 1
    assert changed.publication.unpublished_changes
    assert changed.publication.draft_saved_at == changed.inserted_at

    assert {:ok, {_, [listed], _}} =
             Vxpipe.Persistence.AdminStore.list_flows(Repo, tenant.key, 25, 0)

    assert listed.published_version == 1
    assert listed.unpublished_changes
    assert {:ok, reverted} = Flows.save(tenant.key, third.flow_definition, edit_options)
    refute reverted.publication.unpublished_changes

    assert {:ok, {_, [listed], _}} =
             Vxpipe.Persistence.AdminStore.list_flows(Repo, tenant.key, 25, 0)

    refute listed.unpublished_changes

    assert {:ok, no_op} =
             Flows.publish(tenant.key, reverted.flow_id, reverted.revision, options)

    assert no_op.revision == reverted.revision
    assert no_op.published_at == nil
    assert no_op.publication == reverted.publication
    assert no_op.publication.history == [event]

    assert {:ok, {:ok, nested}} =
             Repo.transaction(fn ->
               Flows.publish(tenant.key, reverted.flow_id, reverted.revision, options)
             end)

    assert nested.publication == no_op.publication

    assert {:ok, still_live} =
             FlowStore.fetch_published_revision(Repo, tenant.key, first.flow_id)

    assert still_live.revision == third.revision
    assert still_live.routes == live.routes
    assert still_live.published_at == live.published_at
  end

  test "legacy allocation history returns only safe numbered refs up to the selected revision", %{
    tenant: tenant,
    options: options
  } do
    initial =
      flow_input()
      |> Map.drop([:entry_caller, :entry_receiver])
      |> Map.merge(%{
        schema_version: "20261128.01",
        incoming_call: %{caller: "caller", handled_by: "assistant"}
      })

    source =
      initial
      |> put_in([:participants, "p7"], initial.participants["assistant"])
      |> put_in([:participants, "p9007199254740992"], initial.participants["assistant"])

    assert {:ok, first} = Flows.save(tenant.key, source, options)

    assert {:ok, second} =
             Flows.save(
               tenant.key,
               initial,
               Keyword.merge(options, flow_id: first.flow_id, base_revision: first.revision)
             )

    operator = Vxpipe.Calls.InstallationOperator.authority()

    assert {:ok, %{flow: opened, participant_key_floor: 7}} =
             Vxpipe.Calls.fetch_operator_flow(operator, tenant.key, first.flow_id, options)

    assert opened.flow_definition == second.flow_definition
    refute Map.has_key?(opened.flow_definition, "participant_key_sequence")
    assert {:ok, 7} = FlowStore.participant_key_floor(Repo, tenant.key, first.flow_id, 2)
    assert {:ok, 0} = FlowStore.participant_key_floor(Repo, tenant.key, first.flow_id, 0)
    assert {:ok, 0} = FlowStore.participant_key_floor(Repo, "other-tenant", first.flow_id, 2)
  end

  test "a name-only editor save cannot retry over a concurrent numbered allocation", %{
    tenant: tenant,
    options: options
  } do
    source =
      flow_input()
      |> Map.drop([:entry_caller, :entry_receiver])
      |> Map.merge(%{
        schema_version: "20261128.01",
        incoming_call: %{caller: "caller", handled_by: "assistant"}
      })

    assert {:ok, first} = Flows.save(tenant.key, source, options)
    update = Keyword.merge(options, flow_id: first.flow_id, base_revision: first.revision)
    parent = self()

    route_id = fn ->
      unless Process.put(:first_route_generated, true) do
        send(parent, {:building_route, self()})

        receive do
          :continue_save -> :ok
        after
          5_000 -> raise "concurrent writer did not finish"
        end
      end

      Ecto.UUID.generate()
    end

    editor =
      Task.async(fn ->
        renamed = put_in(first.flow_definition, ["participants", "assistant", "name"], "Front desk")
        Flows.save(tenant.key, renamed, Keyword.put(update, :uuid_generator, route_id))
      end)

    assert_receive {:building_route, writer}, 5_000

    added =
      first.flow_definition
      |> put_in(["participants", "p1"], first.flow_definition["participants"]["assistant"])
      |> Map.put("participant_key_sequence", 1)

    assert {:ok, winner} = Flows.save(tenant.key, added, update)
    send(writer, :continue_save)
    assert Task.await(editor) == {:error, :revision_conflict}
    assert winner.flow_definition == added
    assert {:error, :not_found} = Flows.fetch(tenant.key, first.flow_id, 3, options)
  end

  test "publication history is bounded and republishing an older source is a new publication", %{
    tenant: tenant,
    options: options
  } do
    assert {:ok, first} = Flows.save(tenant.key, flow_input(), options)

    assert {:ok, initial} =
             Flows.publish(tenant.key, first.flow_id, first.revision, options)

    edit_options =
      options
      |> Keyword.put(:flow_id, first.flow_id)
      |> Keyword.put(:uuid_generator, &Ecto.UUID.generate/0)

    for number <- 2..4 do
      assert {:ok, draft} =
               Flows.save(
                 tenant.key,
                 Map.put(first.flow_definition, "name", "Version #{number}"),
                 edit_options
               )

      assert {:ok, live} =
               Flows.publish(tenant.key, draft.flow_id, draft.revision, options)

      assert live.publication.version == number
    end

    assert {:ok, restored} =
             Flows.publish(tenant.key, first.flow_id, first.revision, options)

    assert restored.publication.version == 5
    assert restored.publication.revision == first.revision
    assert restored.publication.unpublished_changes
    assert Enum.map(restored.publication.history, & &1.version) == [5, 4, 3]
    assert restored.flow_definition == initial.flow_definition

    assert {:error, :not_found} =
             Flows.fetch("another-tenant", first.flow_id, first.revision, options)
  end

  test "a preserved legacy version continues from its existing number", %{
    tenant: tenant,
    options: options
  } do
    assert {:ok, draft} = Flows.save(tenant.key, flow_input(), options)
    assert {:ok, _} = Flows.publish(tenant.key, draft.flow_id, draft.revision, options)
    id = String.to_integer(draft.flow_id)
    Repo.query!("UPDATE flows SET published_version = 6 WHERE id = $1", [id])
    Repo.query!("UPDATE flow_publications SET version = 6 WHERE flow_id = $1", [id])

    assert {:ok, changed} =
             Flows.save(
               tenant.key,
               Map.put(draft.flow_definition, "name", "Next"),
               Keyword.put(options, :flow_id, draft.flow_id)
             )

    assert changed.publication.version == 6

    assert {:ok, published} =
             Flows.publish(tenant.key, draft.flow_id, changed.revision, options)

    assert published.publication.version == 7
    assert Enum.map(published.publication.history, & &1.version) == [7, 6]
  end

  test "flow references are the database primary key", %{tenant: tenant, options: options} do
    assert {:ok, draft} = Flows.save(tenant.key, flow_input(), options)
    assert {id, ""} = Integer.parse(draft.flow_id)
    stored = Repo.get!(Vxpipe.Persistence.Schema.Flow, id)
    assert stored.tenant_id == Repo.get_by!(Vxpipe.Persistence.Schema.Tenant, key: tenant.key).id
    refute :public_id in Vxpipe.Persistence.Schema.Flow.__schema__(:fields)
    assert {:ok, fetched} = Flows.fetch(tenant.key, Integer.to_string(id), 1, options)
    assert fetched.flow_id == draft.flow_id

    for invalid <- ["not-an-id", "0", "-1", "1.5", "9223372036854775808"] do
      assert {:error, :not_found} = Flows.fetch(tenant.key, invalid, 1, options)
      assert {:error, :not_found} = Flows.publish(tenant.key, invalid, 1, options)
    end

    assert {:ok, other, _key} =
             Administration.bootstrap_tenant(
               "Other tenant",
               [:admin],
               Keyword.put(options, :tenant_key_generator, fn -> "BBBBBBBBBBBBBBBB" end)
             )

    assert {:error, :not_found} = Flows.fetch(other.key, draft.flow_id, 1, options)
    assert {:error, :not_found} = Flows.publish(other.key, draft.flow_id, 1, options)

    assert {:error, :not_found} =
             Flows.save(
               other.key,
               flow_input(),
               Keyword.put(options, :flow_id, draft.flow_id)
             )

    assert Repo.aggregate(Vxpipe.Persistence.Schema.Flow, :count) == 1
  end

  test "persists immutable revisions and only resolves the published route", %{
    tenant: tenant,
    options: options
  } do
    assert {:ok, first} = Flows.save(tenant.key, flow_input(), options)
    assert [first_route] = first.routes

    assert {:error, :route_unavailable} =
             Flows.resolve_route(tenant.key, first_route.key, options)

    assert {:ok, published} = Flows.publish(tenant.key, first.flow_id, 1, options)
    assert [published_route] = published.routes
    assert published_route.key == first_route.key
    assert %DateTime{} = published_route.published_at

    changed = Map.put(flow_input(), :name, "Second")

    assert {:ok, second} =
             Flows.save(
               tenant.key,
               changed,
               Keyword.put(options, :flow_id, first.flow_id)
             )

    assert second.revision == 2
    assert {:ok, stored_first} = Flows.fetch(tenant.key, first.flow_id, 1, options)
    assert stored_first.flow_definition["name"] == "First"
    assert second.flow_definition["name"] == "Second"

    assert {:ok, published_second} =
             Flows.publish(tenant.key, second.flow_id, 2, options)

    assert [second_route] = published_second.routes

    assert {:error, :route_unavailable} =
             Flows.resolve_route(tenant.key, first_route.key, options)

    assert {:ok, resolved_second} =
             Flows.resolve_route(tenant.key, second_route.key, options)

    assert resolved_second.flow_revision == 2
    assert Repo.aggregate(FlowRevision, :count) == 2
    assert Repo.aggregate(ParticipantRoute, :count) == 2
  end

  test "save and publish retain API-authored onset choices and reject invalid field values", %{
    tenant: tenant,
    options: options
  } do
    flow_id =
      Enum.reduce([false, true], nil, fn vad, previous_id ->
        save_options =
          if previous_id, do: Keyword.put(options, :flow_id, previous_id), else: options

        input =
          put_in(flow_input(), [:defaults, :capabilities, :speech_to_text], %{
            provider: "morse",
            model: "morse",
            vad: vad
          })

        assert {:ok, saved} = Flows.save(tenant.key, input, save_options)
        assert saved.flow_definition["defaults"]["capabilities"]["speech_to_text"]["vad"] == vad

        assert {:ok, published} =
                 Flows.publish(tenant.key, saved.flow_id, saved.revision, options)

        assert published.flow_definition == saved.flow_definition

        assert {:ok, fetched} =
                 Flows.fetch(tenant.key, saved.flow_id, saved.revision, options)

        assert fetched.flow_definition == saved.flow_definition
        saved.flow_id
      end)

    for invalid <- [nil, "false", 0] do
      input =
        put_in(flow_input(), [:defaults, :capabilities, :speech_to_text], %{
          provider: "morse",
          model: "morse",
          vad: invalid
        })

      assert {:error, error} =
               Flows.save(tenant.key, input, Keyword.put(options, :flow_id, flow_id))

      assert error.details["path"] == ["defaults", "capabilities", "speech_to_text", "vad"]
    end
  end

  test "tenant and route unique constraints reject cross-scope disclosure and duplicates", %{
    tenant: tenant,
    options: options
  } do
    assert {:ok, draft} = Flows.save(tenant.key, flow_input(), options)
    assert [route] = draft.routes
    assert {:ok, _published} = Flows.publish(tenant.key, draft.flow_id, 1, options)

    assert {:error, :route_unavailable} =
             Flows.resolve_route("BBBBBBBBBBBBBBBB", route.key, options)

    duplicate = %{route | flow_revision: 2}

    assert {:error, :participant_route_key_conflict} =
             FlowStore.insert_revision(
               Repo,
               tenant.key,
               %{draft | revision: 2, routes: [duplicate]},
               [duplicate]
             )
  end

  test "rejected publication persists the refreshed caller-ID issues on the same row", c do
    input =
      phone_flow_input()
      |> put_in([:participants, "staff"], %{
        type: "human",
        connection: %{
          service: "primary-phone",
          mode: "dial",
          number: "+15550001201",
          caller_id: %{type: "incoming_number"}
        }
      })
      |> update_in([:defaults, :capabilities], &Map.delete(&1, :model_inference))

    absent =
      Keyword.put(c.options, :number_reader, fn _, _ -> {:ok, %{numbers: [], next_page: nil}} end)

    present =
      Keyword.put(c.options, :number_reader, fn _, %{search: n} ->
        {:ok, %{numbers: [%{number: n}], next_page: nil}}
      end)

    assert {:ok, draft} = Flows.save(c.tenant.key, input, absent)
    assert length(draft.validation_errors) == 2

    assert {:error, {:flow_not_publishable, [%{"code" => "missing_model_selection"}] = issues}} =
             Flows.publish(c.tenant.key, draft.flow_id, draft.revision, present)

    assert {:ok, stored} = Flows.fetch(c.tenant.key, draft.flow_id, draft.revision, present)
    assert stored.validation_errors == issues
    assert is_nil(stored.published_at)
  end

  test "persists and resolves only published inbound telephony routes", %{
    tenant: tenant,
    options: options
  } do
    assert {:ok, draft} = Flows.save(tenant.key, phone_flow_input(), options)
    assert draft.routes == []
    assert [route] = draft.telephony_routes
    assert Repo.aggregate(TelephonyRoute, :count) == 1

    assert {:error, :route_unavailable} =
             Flows.resolve_telephony_route(
               {:tenant, tenant.key},
               route.service,
               route.number,
               options
             )

    assert {:ok, _published} =
             Flows.publish(tenant.key, draft.flow_id, draft.revision, options)

    assert {:ok, resolved} =
             Flows.resolve_telephony_route(
               {:tenant, tenant.key},
               route.service,
               route.number,
               options
             )

    assert resolved.participant_ref == "caller"
    assert resolved.flow_revision == draft.revision

    assert {:error, :invalid_telephony_route} =
             Flows.resolve_telephony_route(
               :application,
               route.service,
               route.number,
               options
             )
  end

  test "drafts may share a number but publishing rejects another spec's active assignment", %{
    tenant: tenant,
    options: options
  } do
    assert {:ok, first} = Flows.save(tenant.key, phone_flow_input(), options)
    assert {:ok, second} = Flows.save(tenant.key, phone_flow_input(), options)
    assert {:ok, _} = Flows.publish(tenant.key, first.flow_id, first.revision, options)

    assert {:error, :phone_number_in_use} =
             Flows.publish(tenant.key, second.flow_id, second.revision, options)

    assert {:ok, failed} =
             Flows.fetch(tenant.key, second.flow_id, second.revision, options)

    assert failed.publication.version == nil
    assert failed.publication.history == []
    assert Repo.aggregate(Vxpipe.Persistence.Schema.FlowPublication, :count) == 1

    assert {:ok, replacement} =
             Flows.save(
               tenant.key,
               phone_flow_input(),
               Keyword.put(options, :flow_id, first.flow_id)
             )

    assert {:ok, _} =
             Flows.publish(tenant.key, first.flow_id, replacement.revision, options)

    assert {:ok, current} =
             Flows.fetch(tenant.key, second.flow_id, second.revision, options)

    assert is_nil(current.published_at)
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

  test "recording warnings persist with the revision and never block publish", %{
    tenant: tenant,
    options: options
  } do
    source = Map.put(flow_input(), :media_policy, %{record_audio: true})
    unavailable = Keyword.put(options, :recording_available, false)

    assert {:ok, draft} = Flows.save(tenant.key, source, unavailable)
    assert draft.validation_errors == []

    assert [
             %{
               "code" => "recording_unavailable",
               "path" => ["media_policy", "record_audio"]
             } = warning
           ] = draft.validation_warnings

    assert is_binary(warning["reason"])

    assert {:ok, published} =
             Flows.publish(tenant.key, draft.flow_id, draft.revision, unavailable)

    assert published.validation_warnings == draft.validation_warnings

    assert {:ok, stored} =
             Flows.fetch(tenant.key, draft.flow_id, draft.revision, unavailable)

    assert stored.validation_warnings == draft.validation_warnings
  end

  defp registries do
    %{
      host_tools: %{}
    }
  end

  defp flow_input do
    %{
      schema_version: "20261128.01",
      name: "First",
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

  defp webhook_flow_input(url) do
    binding = %{
      type: "platform",
      tool: "data_request",
      settings: %{
        url: url,
        export_approved: true,
        success_field: %{section: "crm", variable: "found"}
      }
    }

    flow_input()
    |> Map.put(:call_variables, %{
      sections: %{
        "crm" => %{
          schema: %{"type" => "object", "properties" => %{"found" => %{"type" => "boolean"}}}
        }
      }
    })
    |> put_in([:participants, "assistant", :variable_permissions], %{"crm" => ["read"]})
    |> put_in([:participants, "assistant", :tools], %{"data_request" => binding})
  end

  defp phone_flow_input do
    put_in(flow_input(), [:participants, "caller", :connection], %{
      service: "primary-phone",
      mode: "receive",
      admission: "start_call",
      number: "+15550001000"
    })
  end
end
