defmodule Vxpipe.Calls.CallSpecsTest do
  use ExUnit.Case, async: true

  alias Vxpipe.Calls.{Administration, CallSpecAuthoring, CallSpecs, InstallationOperator}
  alias Vxpipe.Calls.TestMemoryRepository

  test "authorized saves and publishes require an explicit voice for a voice-capable TTS model",
       %{tenant: tenant, options: options} do
    options =
      Keyword.put(options, :provider_credential_repository, {__MODULE__, :speech_languages})

    authority = InstallationOperator.authority()

    source =
      put_in(call_spec_input(), [:defaults, :capabilities, :text_to_speech], %{
        provider: "google",
        model: "gemini-3.1-flash-tts-preview"
      })

    path = ["defaults", "capabilities", "text_to_speech", "options", "voice"]

    assert {:error,
            %Vxpipe.CallEngine.Error{code: :invalid_call_spec, details: %{"path" => ^path}}} =
             CallSpecAuthoring.save(authority, tenant.key, source, options)

    assert {:ok, draft} = CallSpecs.save(tenant.key, source, options)

    assert {:error,
            %Vxpipe.CallEngine.Error{code: :invalid_call_spec, details: %{"path" => ^path}}} =
             CallSpecAuthoring.publish(authority, tenant.key, draft.call_spec_id, 1, options)

    picked =
      put_in(source, [:defaults, :capabilities, :text_to_speech, :options], %{
        voice: "Kore"
      })

    assert {:ok, saved} = CallSpecAuthoring.save(authority, tenant.key, picked, options)

    assert {:ok, _} =
             CallSpecAuthoring.publish(authority, tenant.key, saved.call_spec_id, 1, options)
  end

  test "an agent's TTS override requires its model's own voice option", %{
    tenant: tenant,
    options: options
  } do
    source =
      put_in(call_spec_input(), [:participants, "assistant", :capabilities], %{
        text_to_speech: %{provider: "rime", model: "coda", options: %{voice: "astra"}}
      })

    path = ["participants", "assistant", "capabilities", "text_to_speech", "options", "speaker"]

    assert {:error, %Vxpipe.CallEngine.Error{details: %{"path" => ^path}}} =
             CallSpecAuthoring.save(InstallationOperator.authority(), tenant.key, source, options)
  end

  test "authorized saves and publishes reject guardrails without call-wide Decisions",
       %{tenant: tenant, options: options} do
    authority = InstallationOperator.authority()

    source =
      call_spec_input()
      |> Map.drop([:entry_caller, :entry_receiver])
      |> Map.merge(%{
        schema_version: "20261128.01",
        incoming_call: %{caller: "caller", handled_by: "assistant"}
      })

    guardrails = %{
      "before_turn" => [
        %{
          "question" => "May the agent respond?",
          "required_answer" => "yes"
        }
      ]
    }

    assert {:ok, valid} = CallSpecAuthoring.save(authority, tenant.key, source, options)
    invalid_source = put_in(valid.source, ["participants", "assistant", "guardrails"], guardrails)
    path = ["defaults", "capabilities", "decisions"]

    assert {:error, %Vxpipe.CallEngine.Error{details: %{"path" => ^path}}} =
             CallSpecAuthoring.save(authority, tenant.key, invalid_source, options)

    {TestMemoryRepository, repository} = options[:call_spec_repository]

    stored_source =
      update_in(invalid_source, ["participants", "assistant", "guardrails", "before_turn"], fn
        [question] -> [Map.put(question, "id", "may_respond")]
      end)

    invalid_revision = %{valid | source: stored_source, revision: 2, routes: []}

    assert {:ok, _} =
             TestMemoryRepository.insert_revision(repository, tenant.key, invalid_revision, [])

    assert {:error, %Vxpipe.CallEngine.Error{details: %{"path" => ^path}}} =
             CallSpecAuthoring.publish(authority, tenant.key, valid.call_spec_id, 2, options)
  end

  test "published sources retain distinct default and participant recognition languages", %{
    tenant: tenant,
    options: options
  } do
    options =
      Keyword.put(
        options,
        :provider_credential_repository,
        {__MODULE__, :speech_languages}
      )

    recognition = %{provider: "elevenlabs", model: "scribe_v2_realtime", languages: ["en"]}
    caller = %{recognition | languages: ["fr"]}

    source =
      call_spec_input()
      |> put_in([:defaults, :capabilities, :speech_to_text], recognition)
      |> put_in([:participants, "caller", :capabilities], %{speech_to_text: caller})

    assert {:ok, draft} = CallSpecs.save(tenant.key, source, options)
    assert draft.validation_errors == []
    assert {:ok, _} = CallSpecs.publish(tenant.key, draft.call_spec_id, draft.revision, options)

    assert {:ok, stored} =
             CallSpecs.fetch(tenant.key, draft.call_spec_id, draft.revision, options)

    assert get_in(stored.source, ["defaults", "capabilities", "speech_to_text", "languages"]) == [
             "en"
           ]

    assert get_in(stored.source, [
             "participants",
             "caller",
             "capabilities",
             "speech_to_text",
             "languages"
           ]) == ["fr"]
  end

  def resolve(:speech_languages, tenant_key, provider, "default")
      when provider in ["elevenlabs", "google"] do
    {:ok,
     %Vxpipe.Calls.ResolvedProviderCredential{
       credential: %Vxpipe.Calls.ProviderCredential{
         id: "test-scribe",
         tenant_key: tenant_key,
         provider: provider,
         name: "default",
         auth_kind: "api_key"
       },
       payload: %{"api_key" => "synthetic-scribe"}
     }}
  end

  def with_active(:speech_languages, _tenant_key, _requirements, operation), do: operation.()

  test "opening conflicts survive a server draft reload and block publication and preparation until resolved",
       %{tenant: tenant, options: options} do
    for capabilities <- [
          %{model_inference: %{provider: "fixture", model: "test"}},
          %{speech_to_speech: %{provider: "morse", model: "morse"}}
        ] do
      source =
        call_spec_input()
        |> Map.drop([:entry_caller, :entry_receiver])
        |> Map.merge(%{
          schema_version: "20261125.01",
          incoming_call: %{caller: "caller", handled_by: "assistant"},
          opening_audio: %{type: "text", text: "Keep this announcement."},
          wait_sounds: nil
        })
        |> put_in([:defaults, :capabilities], capabilities)

      assert {:ok, draft} = CallSpecs.save(tenant.key, source, options)
      assert {:ok, stored} = CallSpecs.fetch(tenant.key, draft.call_spec_id, 1, options)

      assert stored.source["opening_audio"] == %{
               "type" => "text",
               "text" => "Keep this announcement."
             }

      assert [%{"details" => %{"path" => ["opening_audio", "type"]}}] = stored.validation_errors

      assert {:error, {:call_spec_not_publishable, _}} =
               CallSpecs.publish(tenant.key, draft.call_spec_id, 1, options)

      assert {:error, _} = Vxpipe.Calls.PreparedCallFactory.build(stored, %{}, :web, options)

      update_options = Keyword.put(options, :call_spec_id, draft.call_spec_id)

      invalid =
        put_in(source, [:participants, "assistant", :tools], %{
          "invalid_tool" => %{type: "host", tool: "unknown"}
        })

      assert {:error, _} = CallSpecs.save(tenant.key, invalid, update_options)
      assert {:error, :not_found} = CallSpecs.fetch(tenant.key, draft.call_spec_id, 2, options)

      assert {:ok, clean} =
               CallSpecs.save(tenant.key, Map.delete(source, :opening_audio), update_options)

      assert clean.validation_errors == []

      assert {:ok, _published} =
               CallSpecs.publish(tenant.key, draft.call_spec_id, clean.revision, options)
    end
  end

  test "rejects application-wide carrier routing before repository lookup" do
    assert {:error, :invalid_telephony_route} =
             CallSpecs.resolve_telephony_route(:application, "phone", "+15550001000", [])
  end

  test "new revisions pin protocol instructions while historical publications stay legacy", %{
    tenant: tenant,
    options: options
  } do
    source = Map.put(call_spec_input(), :wait_sounds, nil)
    assert {:ok, revision} = CallSpecs.save(tenant.key, source, options)

    assert %{"version" => "mode_message_v1", "prompts" => prompts} =
             revision.compiled_metadata["agent_protocol"]

    assert Enum.sort(Map.keys(prompts)) == ["conversation_summary", "llm_dialogue"]
    assert {:ok, prepared} = Vxpipe.Calls.PreparedCallFactory.build(revision, %{}, :web, options)
    assert prepared.plan.agent_protocol == revision.compiled_metadata["agent_protocol"]

    assert {:ok, unchanged} =
             Vxpipe.Calls.PreparedCallFactory.build(
               revision,
               %{},
               :web,
               Keyword.put(options, :agent_protocol_version, :legacy)
             )

    assert unchanged.plan.agent_protocol == prepared.plan.agent_protocol

    historical = %{
      revision
      | compiled_metadata: Map.delete(revision.compiled_metadata, "agent_protocol")
    }

    assert {:ok, legacy} = Vxpipe.Calls.PreparedCallFactory.build(historical, %{}, :web, options)
    assert legacy.plan.agent_protocol == nil

    corrupt = %{
      revision
      | compiled_metadata:
          Map.put(revision.compiled_metadata, "agent_protocol", %{"version" => "future"})
    }

    assert {:error, _} = Vxpipe.Calls.PreparedCallFactory.build(corrupt, %{}, :web, options)

    snapshot = revision.compiled_metadata["agent_protocol"]

    for invalid <- [
          put_in(snapshot, ["prompts", "llm_dialogue", "revision"], String.duplicate("0", 64)),
          update_in(snapshot, ["prompts"], &Map.delete(&1, "llm_dialogue")),
          Map.put(snapshot, "unrecognized", true),
          put_in(snapshot, ["prompts", "shared"], %{"unexpected" => "value"})
        ] do
      malformed = %{
        revision
        | compiled_metadata: Map.put(revision.compiled_metadata, "agent_protocol", invalid)
      }

      assert {:error, _} = Vxpipe.Calls.PreparedCallFactory.build(malformed, %{}, :web, options)
    end
  end

  test "a trusted sample owner can explicitly create a pinned legacy revision", %{
    tenant: tenant,
    options: options
  } do
    assert {:ok, revision} =
             CallSpecs.save(
               tenant.key,
               call_spec_input(),
               Keyword.put(options, :agent_protocol_version, :legacy)
             )

    assert revision.compiled_metadata["agent_protocol"]["version"] == "legacy"
    assert {:ok, prepared} = Vxpipe.Calls.PreparedCallFactory.build(revision, %{}, :web, options)
    assert prepared.plan.agent_protocol == revision.compiled_metadata["agent_protocol"]

    assert {:error, :invalid_protocol} =
             CallSpecs.save(
               tenant.key,
               call_spec_input(),
               Keyword.put(options, :agent_protocol_version, :unknown)
             )
  end

  setup do
    repository = start_supervised!(TestMemoryRepository)

    options = [
      credential_repository: TestMemoryRepository.credential_repository(repository),
      call_spec_repository: TestMemoryRepository.call_spec_repository(repository),
      registries: registries()
    ]

    assert {:ok, tenant, _issued} =
             Administration.bootstrap_tenant("Example tenant", [:admin], options)

    assert {:ok, other_tenant, _issued} =
             Administration.bootstrap_tenant("Other tenant", [:admin], options)

    options =
      Keyword.put(
        options,
        :telephony_service_repository,
        Vxpipe.Calls.TestTelephonyServiceRepository.repository([tenant, other_tenant])
      )

    [tenant: tenant, other_tenant: other_tenant, options: options]
  end

  test "publishes selected tools from saved tenant MCP records and rejects revoked selections", %{
    tenant: tenant,
    options: options
  } do
    source =
      put_in(call_spec_input(), [:participants, "assistant", :tools], %{
        "records__lookup" => %{type: "mcp", integration: "connection", tool: "lookup"}
      })

    record = %{
      id: "connection",
      tenant_key: tenant.key,
      generation: 1,
      status: "connected",
      catalog: [%{"name" => "lookup", "inputSchema" => %{"type" => "object"}}]
    }

    options =
      Keyword.put(
        options,
        :mcp_connection_repository,
        {Vxpipe.Calls.Test.MCPCatalogFixture, {:ok, [record]}}
      )

    assert {:ok, draft} = CallSpecs.save(tenant.key, source, options)
    assert draft.validation_errors == []

    assert {:ok, _published} =
             CallSpecs.publish(tenant.key, draft.call_spec_id, draft.revision, options)

    revoked =
      Keyword.put(
        options,
        :mcp_connection_repository,
        {Vxpipe.Calls.Test.MCPCatalogFixture, {:ok, []}}
      )

    rejected_options = Keyword.put(revoked, :call_spec_id, draft.call_spec_id)
    assert {:error, _} = CallSpecs.save(tenant.key, source, rejected_options)

    assert {:error, :not_found} =
             CallSpecs.fetch(tenant.key, draft.call_spec_id, 2, options)

    assert {:ok, unchanged} = CallSpecs.fetch(tenant.key, draft.call_spec_id, 1, options)
    assert unchanged.source == draft.source
  end

  test "keeps a saved draft route unavailable until publication", %{
    tenant: tenant,
    options: options
  } do
    assert {:ok, draft} = CallSpecs.save(tenant.key, call_spec_input(), options)
    assert draft.revision == 1
    assert draft.published_at == nil
    assert draft.validation_errors == []
    assert [route] = draft.routes

    assert route.key =~
             ~r/\A[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}\z/

    assert {:error, :route_unavailable} =
             CallSpecs.resolve_route(tenant.key, route.key, options)

    assert {:ok, published} =
             CallSpecs.publish(tenant.key, draft.call_spec_id, draft.revision, options)

    assert %DateTime{} = published.published_at

    assert {:ok, resolved} = CallSpecs.resolve_route(tenant.key, route.key, options)
    assert resolved.call_spec_id == draft.call_spec_id
    assert resolved.call_spec_revision == 1
    assert resolved.participant_ref == "caller"
  end

  test "isolates routes by tenant and preserves immutable revisions", %{
    tenant: tenant,
    other_tenant: other_tenant,
    options: options
  } do
    assert {:ok, first} = CallSpecs.save(tenant.key, call_spec_input(), options)
    assert {:ok, first} = CallSpecs.publish(tenant.key, first.call_spec_id, 1, options)
    assert [first_route] = first.routes

    changed = Map.put(call_spec_input(), :name, "Changed")

    assert {:ok, second} =
             CallSpecs.save(
               tenant.key,
               changed,
               Keyword.put(options, :call_spec_id, first.call_spec_id)
             )

    assert second.revision == 2
    assert {:ok, stored_first} = CallSpecs.fetch(tenant.key, first.call_spec_id, 1, options)
    assert stored_first.source["name"] == "Example"
    assert second.source["name"] == "Changed"

    assert {:error, :route_unavailable} =
             CallSpecs.resolve_route(other_tenant.key, first_route.key, options)
  end

  test "rejects unsupported inline selections before saving", %{
    tenant: tenant,
    options: options
  } do
    unsupported =
      put_in(call_spec_input(), [:defaults, :capabilities, :model_inference], "missing-model")

    assert {:error, %Vxpipe.CallEngine.Error{code: :invalid_call_spec}} =
             CallSpecs.save(tenant.key, unsupported, options)
  end

  test "requesting recording without installation storage warns instead of blocking publish", %{
    tenant: tenant,
    options: options
  } do
    source = Map.put(call_spec_input(), :media_policy, %{record_audio: true})
    unavailable = Keyword.put(options, :recording_available, false)

    assert {:ok, draft} = CallSpecs.save(tenant.key, source, unavailable)
    assert draft.validation_errors == []

    assert [
             %{
               "code" => "recording_unavailable",
               "path" => ["media_policy", "record_audio"]
             } = warning
           ] = draft.validation_warnings

    assert is_binary(warning["reason"])

    assert {:ok, published} =
             CallSpecs.publish(tenant.key, draft.call_spec_id, draft.revision, unavailable)

    assert published.validation_warnings == draft.validation_warnings

    assert {:ok, stored} =
             CallSpecs.fetch(tenant.key, draft.call_spec_id, draft.revision, unavailable)

    assert stored.validation_warnings == draft.validation_warnings
  end

  test "requesting recording with installation storage stays silent", %{
    tenant: tenant,
    options: options
  } do
    source = Map.put(call_spec_input(), :media_policy, %{record_audio: true})

    assert {:ok, available} = CallSpecs.save(tenant.key, source, options)
    assert available.validation_errors == []
    assert available.validation_warnings == []

    assert {:ok, _published} =
             CallSpecs.publish(tenant.key, available.call_spec_id, available.revision, options)

    assert {:ok, explicit} =
             CallSpecs.save(
               tenant.key,
               source,
               Keyword.put(options, :recording_available, true)
             )

    assert explicit.validation_warnings == []
  end

  test "a revision without a recording request never warns", %{
    tenant: tenant,
    options: options
  } do
    unavailable = Keyword.put(options, :recording_available, false)

    assert {:ok, draft} = CallSpecs.save(tenant.key, call_spec_input(), unavailable)
    assert draft.validation_errors == []
    assert draft.validation_warnings == []
  end

  test "direction is fixed by the first revision while same-direction edits remain writable", %{
    tenant: tenant,
    options: options
  } do
    incoming =
      call_spec_input()
      |> Map.drop([:entry_caller, :entry_receiver])
      |> Map.put(:schema_version, "20261004.01")
      |> Map.put(:incoming_call, %{caller: "caller", handled_by: "assistant"})

    outgoing =
      incoming
      |> Map.delete(:incoming_call)
      |> Map.put(:outgoing_call, %{callee: "caller", handled_by: "assistant"})
      |> put_in([:participants, "caller", :connection], %{
        service: "primary-phone",
        mode: "dial",
        number: "+15550001000"
      })

    for {original, changed} <- [
          {incoming, outgoing},
          {outgoing, incoming},
          {call_spec_input(), outgoing}
        ] do
      assert {:ok, first} = CallSpecs.save(tenant.key, original, options)
      update_options = Keyword.put(options, :call_spec_id, first.call_spec_id)

      assert {:error, %Vxpipe.CallEngine.Error{code: :invalid_call_spec} = error} =
               CallSpecs.save(tenant.key, changed, update_options)

      assert error.details["reason"] ==
               "cannot be changed after creation; create a new call spec"

      assert {:error, :not_found} = CallSpecs.fetch(tenant.key, first.call_spec_id, 2, options)

      assert {:ok, second} =
               CallSpecs.save(tenant.key, Map.put(original, :name, "Renamed"), update_options)

      assert second.revision == 2
      assert second.compiled_metadata["direction"] == first.compiled_metadata["direction"]
    end
  end

  test "rejects private material instead of persisting it in a call spec revision", %{
    tenant: tenant,
    options: options
  } do
    source = Map.put(call_spec_input(), :api_key, "must-not-be-stored")

    assert {:error, %Vxpipe.CallEngine.Error{code: :private_call_spec_material} = error} =
             CallSpecs.save(tenant.key, source, options)

    assert error.details == %{
             "path" => ["api_key"],
             "reason" => "must not contain credentials or secrets"
           }

    nested =
      put_in(call_spec_input(), [:participants, "assistant", :tools], %{
        "lookup" => %{"options" => [%{"authorization" => "must-not-be-stored"}]}
      })

    assert {:error, %Vxpipe.CallEngine.Error{} = nested_error} =
             CallSpecs.save(tenant.key, nested, options)

    assert nested_error.details["path"] == [
             "participants",
             "assistant",
             "tools",
             "lookup",
             "options",
             "0",
             "authorization"
           ]
  end

  test "stores provider-neutral phone intent metadata without creating a web join route", %{
    tenant: tenant,
    options: options
  } do
    source =
      call_spec_input()
      |> put_in([:participants, "assistant", :transfers], ["phone-support"])
      |> put_in([:participants, "phone-support"], %{
        type: "human",
        connection: %{
          service: "primary-phone",
          mode: "dial",
          number: "+15550001001"
        }
      })

    assert {:ok, draft} = CallSpecs.save(tenant.key, source, options)

    assert %{
             "admission" => "transfer",
             "mode" => "dial",
             "number" => "+15550001001",
             "service" => "primary-phone"
           } = draft.compiled_metadata["participants"]["phone-support"]["connection"]

    assert Enum.map(draft.routes, & &1.participant_ref) == ["caller"]
  end

  test "publishes an inbound phone route resolved through its configured service", %{
    tenant: tenant,
    other_tenant: other_tenant,
    options: options
  } do
    source =
      put_in(call_spec_input(), [:participants, "caller", :connection], %{
        service: "primary-phone",
        mode: "receive",
        admission: "start_call",
        number: "+15550001000"
      })

    assert {:ok, draft} = CallSpecs.save(tenant.key, source, options)
    assert draft.routes == []

    assert [route] = draft.telephony_routes
    assert route.service == "primary-phone"
    assert route.number == "+15550001000"
    assert route.participant_ref == "caller"

    assert {:error, :route_unavailable} =
             CallSpecs.resolve_telephony_route(
               {:tenant, tenant.key},
               "primary-phone",
               "+15550001000",
               options
             )

    assert {:ok, _published} =
             CallSpecs.publish(tenant.key, draft.call_spec_id, draft.revision, options)

    assert {:ok, resolved} =
             CallSpecs.resolve_telephony_route(
               {:tenant, tenant.key},
               "primary-phone",
               "+15550001000",
               options
             )

    assert resolved.call_spec_id == draft.call_spec_id
    assert resolved.call_spec_revision == draft.revision

    assert {:error, :invalid_telephony_route} =
             CallSpecs.resolve_telephony_route(
               :application,
               "primary-phone",
               "+15550001000",
               options
             )

    assert {:ok, other_draft} = CallSpecs.save(other_tenant.key, source, options)

    assert {:ok, _other_published} =
             CallSpecs.publish(
               other_tenant.key,
               other_draft.call_spec_id,
               other_draft.revision,
               options
             )

    assert {:ok, ^resolved} =
             CallSpecs.resolve_telephony_route(
               {:tenant, tenant.key},
               "primary-phone",
               "+15550001000",
               options
             )

    assert {:ok, other_resolved} =
             CallSpecs.resolve_telephony_route(
               {:tenant, other_tenant.key},
               "primary-phone",
               "+15550001000",
               options
             )

    assert other_resolved.tenant_key == other_tenant.key
  end

  test "saves and publishes a new outgoing spec without an inbound entry route", %{
    tenant: tenant,
    options: options
  } do
    source =
      call_spec_input()
      |> Map.drop([:entry_caller, :entry_receiver])
      |> Map.put(:schema_version, "20261004.01")
      |> Map.put(:outgoing_call, %{callee: "caller", handled_by: "assistant"})
      |> put_in([:participants, "caller", :connection], %{
        service: "primary-phone",
        mode: "dial",
        number: "+15550001000"
      })

    assert {:ok, draft} = CallSpecs.save(tenant.key, source, options)
    assert draft.routes == []
    assert draft.telephony_routes == []
    assert draft.validation_errors == []
    assert draft.compiled_metadata["direction"] == "outgoing"
    assert draft.compiled_metadata["ring_timeout_ms"] == 30_000

    assert {:ok, published} =
             CallSpecs.publish(tenant.key, draft.call_spec_id, draft.revision, options)

    assert published.routes == []
    assert published.telephony_routes == []
  end

  test "new incoming source saves and publishes beside executable legacy revisions", %{
    tenant: tenant,
    options: options
  } do
    assert {:ok, legacy} = CallSpecs.save(tenant.key, call_spec_input(), options)
    assert {:ok, legacy} = CallSpecs.publish(tenant.key, legacy.call_spec_id, 1, options)

    source =
      call_spec_input()
      |> Map.drop([:entry_caller, :entry_receiver])
      |> Map.put(:schema_version, "20261004.01")
      |> Map.put(:incoming_call, %{caller: "caller", handled_by: "assistant"})

    assert {:ok, modern} = CallSpecs.save(tenant.key, source, options)
    assert {:ok, modern} = CallSpecs.publish(tenant.key, modern.call_spec_id, 1, options)
    assert {:ok, stored} = CallSpecs.fetch(tenant.key, legacy.call_spec_id, 1, options)
    assert stored.source["schema_version"] == "20260915.01"
    assert stored.source["entry_caller"] == "caller"

    for revision <- [legacy, modern] do
      assert [route] = revision.routes
      assert {:ok, resolved} = CallSpecs.resolve_route(tenant.key, route.key, options)
      assert resolved.call_spec_id == revision.call_spec_id
    end
  end

  test "preparation digest includes the outgoing deadline", %{tenant: tenant, options: options} do
    source =
      call_spec_input()
      |> Map.drop([:entry_caller, :entry_receiver])
      |> Map.put(:schema_version, "20261004.01")
      |> Map.put(:outgoing_call, %{
        callee: "caller",
        handled_by: "assistant",
        ring_timeout_ms: 5_000
      })
      |> Map.put(:wait_sounds, nil)
      |> put_in([:participants, "caller", :connection], %{
        service: "primary-phone",
        mode: "dial",
        number: "+15550001000"
      })

    assert {:ok, revision} = CallSpecs.save(tenant.key, source, options)

    options =
      options ++
        [
          call_id_generator: fn -> "fixed-call" end,
          room_id_generator: fn -> "fixed-room" end,
          actor_id_generator: fn -> "fixed-actor" end
        ]

    assert {:ok, first} =
             Vxpipe.Calls.PreparedCallFactory.build(revision, %{}, :telephony, options)

    changed = %{
      revision
      | source: put_in(revision.source, ["outgoing_call", "ring_timeout_ms"], 60_000)
    }

    assert {:ok, second} =
             Vxpipe.Calls.PreparedCallFactory.build(changed, %{}, :telephony, options)

    assert first.plan.direction == :outgoing
    assert first.plan.ring_timeout_ms == 5_000
    assert second.plan.ring_timeout_ms == 60_000
    refute first.plan_digest == second.plan_digest

    assert first.plan_digest ==
             :crypto.hash(:sha256, :erlang.term_to_binary(first.plan, [:deterministic]))
  end

  test "operator read selects latest or historical source with current publication metadata", %{
    tenant: tenant,
    other_tenant: other,
    options: options
  } do
    authority = Vxpipe.Calls.InstallationOperator.authority()
    {:ok, first} = CallSpecs.save(tenant.key, call_spec_input(), options)
    {:ok, _} = CallSpecs.publish(tenant.key, first.call_spec_id, 1, options)

    {:ok, _} =
      CallSpecs.save(
        tenant.key,
        Map.put(call_spec_input(), :name, "Next"),
        Keyword.put(options, :call_spec_id, first.call_spec_id)
      )

    assert {:ok, %{call_spec: latest, latest_revision: 2, published_revision: 1}} =
             Vxpipe.Calls.fetch_operator_call_spec(
               authority,
               tenant.key,
               first.call_spec_id,
               options
             )

    assert latest.revision == 2
    assert latest.source["name"] == "Next"

    assert {:ok, %{call_spec: historical, published_revision: 1}} =
             Vxpipe.Calls.fetch_operator_call_spec(
               authority,
               tenant.key,
               first.call_spec_id,
               Keyword.put(options, :revision, 1)
             )

    assert historical.source_digest == first.source_digest

    assert {:error, :not_found} =
             Vxpipe.Calls.fetch_operator_call_spec(
               authority,
               other.key,
               first.call_spec_id,
               options
             )

    assert {:error, :installation_operator_required} =
             Vxpipe.Calls.fetch_operator_call_spec(nil, tenant.key, first.call_spec_id, options)

    assert {:error, :invalid_request} =
             Vxpipe.Calls.fetch_operator_call_spec(
               authority,
               tenant.key,
               first.call_spec_id,
               Keyword.put(options, :revision, 0)
             )
  end

  test "tenant API admins read draft, latest and historical source with publication metadata", %{
    tenant: tenant,
    options: options
  } do
    authority = %Vxpipe.Calls.Principal{
      tenant_key: tenant.key,
      api_key_id: "key",
      scopes: MapSet.new([:admin])
    }

    {:ok, first} = CallSpecs.save(tenant.key, call_spec_input(), options)

    assert {:ok, %{call_spec: ^first, latest_revision: 1, published_revision: nil}} =
             Vxpipe.Calls.fetch_operator_call_spec(
               authority,
               tenant.key,
               first.call_spec_id,
               options
             )

    {:ok, _} = CallSpecs.publish(tenant.key, first.call_spec_id, 1, options)

    {:ok, second} =
      CallSpecs.save(
        tenant.key,
        Map.put(call_spec_input(), :name, "Latest"),
        Keyword.put(options, :call_spec_id, first.call_spec_id)
      )

    assert {:ok, %{call_spec: ^second, latest_revision: 2, published_revision: 1}} =
             Vxpipe.Calls.fetch_operator_call_spec(
               authority,
               tenant.key,
               first.call_spec_id,
               options
             )

    assert {:ok, %{call_spec: historical, latest_revision: 2, published_revision: 1}} =
             Vxpipe.Calls.fetch_operator_call_spec(
               authority,
               tenant.key,
               first.call_spec_id,
               Keyword.put(options, :revision, 1)
             )

    assert historical.source == first.source
    assert historical.source_digest == first.source_digest

    assert {:error, :not_found} =
             Vxpipe.Calls.fetch_operator_call_spec(authority, tenant.key, "missing", options)
  end

  test "tenant spec reads deny calls-only and foreign principals before storage", %{
    tenant: tenant
  } do
    authority = %Vxpipe.Calls.Principal{
      tenant_key: tenant.key,
      api_key_id: "key",
      scopes: MapSet.new([:admin])
    }

    for {principal, key, reason} <- [
          {authority, "BBBBBBBBBBBBBBBB", :tenant_access_forbidden},
          {%{authority | scopes: MapSet.new([:calls])}, tenant.key, :insufficient_scope}
        ] do
      assert {:error, ^reason} =
               Vxpipe.Calls.fetch_operator_call_spec(principal, key, "spec",
                 call_spec_repository: {__MODULE__, :must_not_call}
               )
    end
  end

  defp registries do
    %{
      host_tools: %{}
    }
  end

  defp call_spec_input do
    %{
      schema_version: "20260915.01",
      name: "Example",
      entry_caller: "caller",
      entry_receiver: "assistant",
      defaults: %{capabilities: %{model_inference: %{provider: "fixture", model: "test"}}},
      participants: %{
        "caller" => %{
          type: "human",
          connection: %{service: "web", mode: "receive", admission: "start_call"}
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
