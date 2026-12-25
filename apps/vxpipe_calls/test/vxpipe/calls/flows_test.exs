defmodule Vxpipe.Calls.FlowsTest do
  use ExUnit.Case, async: true

  alias Vxpipe.Calls.{Administration, FlowAuthoring, Flows, InstallationOperator}
  alias Vxpipe.Calls.TestMemoryRepository

  test "incoming phone settings survive reopening and publication", %{
    tenant: tenant,
    options: options
  } do
    options =
      Keyword.put(options, :number_reader, fn _, %{search: number} ->
        {:ok, %{numbers: [%{number: number}], next_page: nil}}
      end)

    source =
      flow_input()
      |> put_in([:defaults, :capabilities], %{})
      |> update_in([:participants], &Map.delete(&1, "assistant"))
      |> put_in([:incoming_call], %{
        caller: "caller",
        handled_by: "desk",
        phone_handler: %{fallback: "second"}
      })
      |> put_in([:participants, "caller", :connection], %{
        service: "primary-phone",
        mode: "receive",
        admission: "start_call",
        number: "+15550001000"
      })
      |> put_in([:participants, "desk"], %{
        type: "human",
        connection: %{
          service: "primary-phone",
          mode: "dial",
          number: "+15550001001",
          caller_id: %{type: "incoming_number"},
          ring_timeout_ms: 20000
        }
      })

    backup =
      source.participants["desk"]
      |> put_in([:connection, :number], "+15550001002")
      |> update_in([:connection], &Map.delete(&1, :ring_timeout_ms))

    source = put_in(source, [:participants, "second"], backup)
    assert {:ok, draft} = Flows.save(tenant.key, source, options)
    assert draft.validation_errors == []
    assert {:ok, stored} = Flows.fetch(tenant.key, draft.flow_id, draft.revision, options)
    assert stored.flow_definition["incoming_call"]["phone_handler"] == %{"fallback" => "second"}
    assert stored.flow_definition["participants"]["desk"]["connection"]["ring_timeout_ms"] == 20000
    assert {:ok, published} = Flows.publish(tenant.key, draft.flow_id, draft.revision, options)

    assert published.compiled_metadata["participants"]["desk"]["connection"]["ring_timeout_ms"] ==
             20000

    assert published.compiled_metadata["phone_handler"] == %{"fallback" => "second"}

    assert {:ok, no_backup} =
             Flows.save(
               tenant.key,
               put_in(source, [:incoming_call, :phone_handler], %{}),
               options
             )

    assert no_backup.compiled_metadata["phone_handler"] == %{}
    assert {:ok, legacy} = Flows.save(tenant.key, flow_input(), options)
    refute Map.has_key?(legacy.compiled_metadata, "phone_handler")

    refute Map.has_key?(
             published.compiled_metadata["participants"]["second"]["connection"],
             "ring_timeout_ms"
           )
  end

  test "authorized saves and publishes require an explicit voice for a voice-capable TTS model",
       %{tenant: tenant, options: options} do
    options =
      Keyword.put(options, :provider_credential_repository, {__MODULE__, :speech_languages})

    authority = InstallationOperator.authority()

    source =
      put_in(flow_input(), [:defaults, :capabilities, :text_to_speech], %{
        provider: "google",
        model: "gemini-3.1-flash-tts-preview"
      })

    path = ["defaults", "capabilities", "text_to_speech", "options", "voice"]

    assert {:error, %Vxpipe.CallEngine.Error{code: :invalid_flow, details: %{"path" => ^path}}} =
             FlowAuthoring.save(authority, tenant.key, source, options)

    assert {:ok, draft} = Flows.save(tenant.key, source, options)

    assert {:error, %Vxpipe.CallEngine.Error{code: :invalid_flow, details: %{"path" => ^path}}} =
             FlowAuthoring.publish(authority, tenant.key, draft.flow_id, 1, options)

    picked =
      put_in(source, [:defaults, :capabilities, :text_to_speech, :options], %{
        voice: "Kore"
      })

    assert {:ok, saved} = FlowAuthoring.save(authority, tenant.key, picked, options)

    assert {:ok, _} =
             FlowAuthoring.publish(authority, tenant.key, saved.flow_id, 1, options)
  end

  test "an agent's TTS override requires its model's own voice option", %{
    tenant: tenant,
    options: options
  } do
    source =
      put_in(flow_input(), [:participants, "assistant", :capabilities], %{
        text_to_speech: %{provider: "rime", model: "coda", options: %{voice: "astra"}}
      })

    path = ["participants", "assistant", "capabilities", "text_to_speech", "options", "speaker"]

    assert {:error, %Vxpipe.CallEngine.Error{details: %{"path" => ^path}}} =
             FlowAuthoring.save(InstallationOperator.authority(), tenant.key, source, options)
  end

  test "a flow missing Decisions saves with a draft issue and rejects publication",
       %{tenant: tenant, options: options} do
    authority = InstallationOperator.authority()

    source =
      flow_input()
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

    assert {:ok, valid} = FlowAuthoring.save(authority, tenant.key, source, options)
    assert valid.validation_errors == []

    invalid_source = put_in(valid.flow_definition, ["participants", "assistant", "guardrails"], guardrails)
    path = ["defaults", "capabilities", "decisions"]

    assert {:ok, draft} =
             FlowAuthoring.save(
               authority,
               tenant.key,
               invalid_source,
               Keyword.put(options, :flow_id, valid.flow_id)
             )

    assert [%{"details" => %{"path" => ^path}}] = draft.validation_errors

    assert {:error, {:flow_not_publishable, _}} =
             FlowAuthoring.publish(authority, tenant.key, draft.flow_id, draft.revision, options)

    {TestMemoryRepository, repository} = options[:flow_repository]

    stored_source =
      update_in(invalid_source, ["participants", "assistant", "guardrails", "before_turn"], fn
        [question] -> [Map.put(question, "id", "may_respond")]
      end)

    invalid_revision = %{
      draft
      | flow_definition: stored_source,
        revision: draft.revision + 1,
        routes: []
    }

    assert {:ok, _} =
             TestMemoryRepository.insert_revision(repository, tenant.key, invalid_revision, [])

    assert {:error, {:flow_not_publishable, _}} =
             FlowAuthoring.publish(
               authority,
               tenant.key,
               invalid_revision.flow_id,
               invalid_revision.revision,
               options
             )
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
    staff = %{recognition | languages: ["fr"]}

    source =
      flow_input()
      |> put_in([:defaults, :capabilities, :speech_to_text], recognition)
      |> put_in([:participants, "staff"], %{
        type: "human",
        connection: %{service: "web", mode: "receive", admission: "transfer"},
        capabilities: %{speech_to_text: staff}
      })

    assert {:ok, draft} = Flows.save(tenant.key, source, options)
    assert draft.validation_errors == []
    assert {:ok, _} = Flows.publish(tenant.key, draft.flow_id, draft.revision, options)

    assert {:ok, stored} =
             Flows.fetch(tenant.key, draft.flow_id, draft.revision, options)

    assert get_in(stored.flow_definition, ["defaults", "capabilities", "speech_to_text", "languages"]) == [
             "en"
           ]

    assert get_in(stored.flow_definition, [
             "participants",
             "staff",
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
    for {model_type, capabilities, complete} <- [
          {"llm",
           %{
             model_inference: %{provider: "fixture", model: "test"},
             speech_to_text: %{provider: "morse", model: "morse"}
           },
           %{
             model_inference: %{provider: "fixture", model: "test"},
             text_to_speech: %{provider: "morse", model: "morse"},
             speech_to_text: %{provider: "morse", model: "morse"}
           }},
          {"speech_to_speech", %{speech_to_speech: %{provider: "morse", model: "morse"}},
           %{
             speech_to_speech: %{provider: "morse", model: "morse"},
             speech_to_text: %{provider: "morse", model: "morse"}
           }}
        ] do
      source =
        flow_input()
        |> Map.drop([:entry_caller, :entry_receiver])
        |> Map.merge(%{
          schema_version: "20261128.01",
          incoming_call: %{caller: "caller", handled_by: "assistant"},
          wait_sounds: nil
        })
        |> put_in([:defaults, :model_type], model_type)
        |> put_in([:defaults, :capabilities], capabilities)
        |> put_in([:participants, "__entry__"], %{
          type: "entry",
          opening: %{type: "text", text: "Keep this announcement."}
        })

      assert {:ok, draft} = Flows.save(tenant.key, source, options)
      assert {:ok, stored} = Flows.fetch(tenant.key, draft.flow_id, 1, options)

      assert get_in(stored.flow_definition, ["participants", "__entry__", "opening"]) == %{
               "type" => "text",
               "text" => "Keep this announcement."
             }

      assert Enum.any?(stored.validation_errors, fn
               %{
                 "code" => "missing_model_selection",
                 "details" => %{
                   "path" => ["participants", "__entry__", "opening"],
                   "reason" =>
                     "Choose an Entry voice or set Call settings → Models → Text-to-Speech for the spoken opening."
                 }
               } ->
                 true

               _ ->
                 false
             end)

      assert {:error, {:flow_not_publishable, _}} =
               Flows.publish(tenant.key, draft.flow_id, 1, options)

      assert {:error, _} = Vxpipe.Calls.PreparedCallFactory.build(stored, %{}, :web, options)

      update_options = Keyword.put(options, :flow_id, draft.flow_id)

      invalid =
        put_in(source, [:participants, "assistant", :tools], %{
          "invalid_tool" => %{type: "host", tool: "unknown"}
        })

      assert {:error, _} = Flows.save(tenant.key, invalid, update_options)
      assert {:error, :not_found} = Flows.fetch(tenant.key, draft.flow_id, 2, options)

      clean_source =
        source
        |> put_in([:participants, "__entry__"], %{type: "entry"})
        |> put_in([:defaults, :capabilities], complete)

      assert {:ok, clean} = Flows.save(tenant.key, clean_source, update_options)

      assert clean.validation_errors == []

      assert {:ok, _published} =
               Flows.publish(tenant.key, draft.flow_id, clean.revision, options)
    end
  end

  test "rejects application-wide carrier routing before repository lookup" do
    assert {:error, :invalid_telephony_route} =
             Flows.resolve_telephony_route(:application, "phone", "+15550001000", [])
  end

  test "new revisions pin protocol instructions and upgrade historical publications when preparing a call",
       %{
         tenant: tenant,
         options: options
       } do
    source = Map.put(flow_input(), :wait_sounds, nil)
    assert {:ok, revision} = Flows.save(tenant.key, source, options)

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
    assert legacy.plan.agent_protocol == prepared.plan.agent_protocol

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

  test "obsolete save options cannot select the legacy protocol", %{
    tenant: tenant,
    options: options
  } do
    assert {:ok, revision} =
             Flows.save(
               tenant.key,
               flow_input(),
               Keyword.put(options, :agent_protocol_version, :legacy)
             )

    assert revision.compiled_metadata["agent_protocol"]["version"] == "mode_message_v1"
  end

  setup do
    repository = start_supervised!(TestMemoryRepository)

    options = [
      credential_repository: TestMemoryRepository.credential_repository(repository),
      flow_repository: TestMemoryRepository.flow_repository(repository),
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

  test "previously generated MCP aliases compile with a readable name and their saved visibility",
       data do
    id = "50000002-0000-4000-8000-000000000002"
    old = "mcp_create_note_855e604a272c"

    selection = %{
      type: "mcp",
      integration: id,
      tool: "create_note",
      conversation_mode: "non_blocking"
    }

    record = %{
      id: id,
      tenant_key: data.tenant.key,
      server_name: "mimepad",
      generation: 1,
      status: "connected",
      catalog: [%{"name" => "create_note", "inputSchema" => %{"type" => "object"}}]
    }

    options =
      Keyword.put(
        data.options,
        :mcp_connection_repository,
        {Vxpipe.Calls.Test.MCPCatalogFixture, {:ok, [record]}}
      )

    picker = Vxpipe.Calls.EditorToolCatalog.list(data.tenant.key, options)

    assert [%{registered_name: "mimepad__create_note", integration: ^id, tool: "create_note"}] =
             Enum.filter(picker.tools, &(&1.type == "mcp"))

    input =
      flow_input()
      |> put_in([:participants, "assistant", :tools], %{
        old => selection,
        "manual_alias" => selection
      })
      |> Map.put(:tool_visibility_overrides, %{"assistant" => %{old => "full"}})

    assert {:ok, flow} = Vxpipe.CallEngine.FlowDefinition.new(input, resource_id: "notes", revision: 1)

    assert {:ok, invocation} =
             Vxpipe.CallEngine.CallInvocation.new(
               %{
                 flow: %{id: "notes", revision: 1},
                 initial_variables: %{},
                 transport: %{type: "web"}
               },
               tenant_id: data.tenant.key,
               actor_id: "operator",
               call_id: "call",
               room_id: "room"
             )

    assert {:ok, plan} = Vxpipe.Calls.CallPlanCompiler.compile(flow, invocation, options)
    agent = plan.participants["assistant"]

    assert Enum.sort(Map.keys(agent.tools)) == [
             "manual_alias",
             "mimepad__create_note"
           ]

    binding = Map.fetch!(agent.tools, "mimepad__create_note")
    assert binding.name == "mimepad__create_note"
    assert binding.conversation_mode == :non_blocking
    assert binding.remote.integration_id == id
    assert binding.remote.remote_name == "create_note"

    assert plan.tool_visibility.overrides[agent.participant_id] == %{
             "mimepad__create_note" => :full
           }
  end

  test "a bound legacy MCP alias follows its effective registration through publication", data do
    id = "50000002-0000-4000-8000-000000000002"
    old = "mcp_create_note_855e604a272c"
    occupied = "mimepad__create_note"
    effective = occupied <> "_2"
    target = %{"type" => "mcp", "integration" => id, "tool" => "create_note"}
    prompt = "📝 Use @tool:#{old} or @tool:#{occupied}."

    mentions =
      Enum.map([old, occupied], fn ref ->
        token = "@tool:" <> ref
        {start, len} = :binary.match(prompt, token)

        %{
          "start" => start,
          "end" => start + len,
          "text" => token,
          "kind" => "tool",
          "tool_ref" => ref,
          "target" => target
        }
      end)

    source =
      flow_input()
      |> Map.drop([:entry_caller, :entry_receiver])
      |> Map.merge(%{
        schema_version: "20261128.01",
        incoming_call: %{caller: "caller", handled_by: "assistant"}
      })
      |> put_in([:participants, "assistant", :prompt], prompt)
      |> put_in([:participants, "assistant", :prompt_mentions], mentions)
      |> put_in([:participants, "assistant", :tools], %{old => target, occupied => target})

    record = %{
      id: id,
      tenant_key: data.tenant.key,
      server_name: "mimepad",
      generation: 1,
      status: "connected",
      catalog: [%{"name" => "create_note", "inputSchema" => %{"type" => "object"}}]
    }

    catalog_options = fn records ->
      Keyword.put(
        data.options,
        :mcp_connection_repository,
        {Vxpipe.Calls.Test.MCPCatalogFixture, {:ok, records}}
      )
    end

    options = catalog_options.([record])

    assert {:ok, draft} = Flows.save(data.tenant.key, source, options)
    assert draft.validation_errors == []

    assert {:ok, revision} =
             Flows.publish(data.tenant.key, draft.flow_id, draft.revision, options)

    assert get_in(revision.flow_definition, ["participants", "assistant", "prompt_mentions"]) == mentions
    assert {:ok, prepared} = Vxpipe.Calls.PreparedCallFactory.build(revision, %{}, :web, options)
    agent = prepared.plan.participants["assistant"]
    assert agent.prompt == "📝 Use #{effective} or #{occupied}."
    assert Map.keys(agent.tools) |> Enum.sort() == [occupied, effective]
    assert agent.tools[effective].remote.integration_id == id
    assert agent.tools[effective].remote.remote_name == "create_note"

    assert {:error, _reason} =
             Vxpipe.Calls.PreparedCallFactory.build(revision, %{}, :web, catalog_options.([]))

    refreshed = %{
      record
      | generation: 2,
        catalog: [%{"name" => "list_notes", "inputSchema" => %{"type" => "object"}}]
    }

    refreshed_options = catalog_options.([refreshed])

    assert {:error, %Vxpipe.CallEngine.Error{code: :flow_resolution_failed}} =
             Vxpipe.Calls.PreparedCallFactory.build(revision, %{}, :web, refreshed_options)

    assert {:ok, unchanged} =
             Flows.fetch(data.tenant.key, draft.flow_id, draft.revision, refreshed_options)

    assert unchanged.flow_definition == revision.flow_definition
    assert unchanged.source_digest == revision.source_digest
  end

  test "publishes selected tools from saved tenant MCP records and rejects revoked selections", %{
    tenant: tenant,
    options: options
  } do
    record = %{
      id: "00000001-0000-4000-8000-000000000001",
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

    [tool] =
      Enum.filter(
        Vxpipe.Calls.EditorToolCatalog.list(tenant.key, options).tools,
        &(&1.type == "mcp")
      )

    source =
      put_in(flow_input(), [:participants, "assistant", :tools], %{
        tool.registered_name => %{type: "mcp", integration: tool.integration, tool: tool.tool}
      })

    assert {:ok, draft} = Flows.save(tenant.key, source, options)
    assert draft.validation_errors == []

    assert {:ok, _published} =
             Flows.publish(tenant.key, draft.flow_id, draft.revision, options)

    revoked =
      Keyword.put(
        options,
        :mcp_connection_repository,
        {Vxpipe.Calls.Test.MCPCatalogFixture, {:ok, []}}
      )

    rejected_options = Keyword.put(revoked, :flow_id, draft.flow_id)
    assert {:error, _} = Flows.save(tenant.key, source, rejected_options)

    assert {:error, :not_found} =
             Flows.fetch(tenant.key, draft.flow_id, 2, options)

    assert {:ok, unchanged} = Flows.fetch(tenant.key, draft.flow_id, 1, options)
    assert unchanged.flow_definition == draft.flow_definition
  end

  test "keeps a saved draft route unavailable until publication", %{
    tenant: tenant,
    options: options
  } do
    assert {:ok, draft} = Flows.save(tenant.key, flow_input(), options)
    assert draft.revision == 1
    assert draft.published_at == nil
    assert draft.validation_errors == []
    assert [route] = draft.routes

    assert route.key =~
             ~r/\A[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}\z/

    assert {:error, :route_unavailable} =
             Flows.resolve_route(tenant.key, route.key, options)

    assert {:ok, published} =
             Flows.publish(tenant.key, draft.flow_id, draft.revision, options)

    assert %DateTime{} = published.published_at

    assert {:ok, resolved} = Flows.resolve_route(tenant.key, route.key, options)
    assert resolved.flow_id == draft.flow_id
    assert resolved.flow_revision == 1
    assert resolved.participant_ref == "caller"
  end

  test "isolates routes by tenant and preserves immutable revisions", %{
    tenant: tenant,
    other_tenant: other_tenant,
    options: options
  } do
    assert {:ok, first} = Flows.save(tenant.key, flow_input(), options)
    assert {:ok, first} = Flows.publish(tenant.key, first.flow_id, 1, options)
    assert [first_route] = first.routes

    changed = Map.put(flow_input(), :name, "Changed")

    assert {:ok, second} =
             Flows.save(
               tenant.key,
               changed,
               Keyword.put(options, :flow_id, first.flow_id)
             )

    assert second.revision == 2
    assert {:ok, stored_first} = Flows.fetch(tenant.key, first.flow_id, 1, options)
    assert stored_first.flow_definition["name"] == "Example"
    assert second.flow_definition["name"] == "Changed"

    assert {:error, :route_unavailable} =
             Flows.resolve_route(other_tenant.key, first_route.key, options)
  end

  test "rejects unsupported inline selections before saving", %{
    tenant: tenant,
    options: options
  } do
    unsupported =
      put_in(flow_input(), [:defaults, :capabilities, :model_inference], "missing-model")

    assert {:error, %Vxpipe.CallEngine.Error{code: :invalid_flow}} =
             Flows.save(tenant.key, unsupported, options)
  end

  test "requesting recording without installation storage warns instead of blocking publish", %{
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

  test "requesting recording with installation storage stays silent", %{
    tenant: tenant,
    options: options
  } do
    source = Map.put(flow_input(), :media_policy, %{record_audio: true})

    assert {:ok, available} = Flows.save(tenant.key, source, options)
    assert available.validation_errors == []
    assert available.validation_warnings == []

    assert {:ok, _published} =
             Flows.publish(tenant.key, available.flow_id, available.revision, options)

    assert {:ok, explicit} =
             Flows.save(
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

    assert {:ok, draft} = Flows.save(tenant.key, flow_input(), unavailable)
    assert draft.validation_errors == []
    assert draft.validation_warnings == []
  end

  test "direction is fixed by the first revision while same-direction edits remain writable", %{
    tenant: tenant,
    options: options
  } do
    incoming =
      flow_input()
      |> Map.drop([:entry_caller, :entry_receiver])
      |> Map.put(:schema_version, "20261128.01")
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
          {flow_input(), outgoing}
        ] do
      assert {:ok, first} = Flows.save(tenant.key, original, options)
      update_options = Keyword.put(options, :flow_id, first.flow_id)

      assert {:error, %Vxpipe.CallEngine.Error{code: :invalid_flow} = error} =
               Flows.save(tenant.key, changed, update_options)

      assert error.details["reason"] ==
               "cannot be changed after creation; create a new flow"

      assert {:error, :not_found} = Flows.fetch(tenant.key, first.flow_id, 2, options)

      assert {:ok, second} =
               Flows.save(tenant.key, Map.put(original, :name, "Renamed"), update_options)

      assert second.revision == 2
      assert second.compiled_metadata["direction"] == first.compiled_metadata["direction"]
    end
  end

  test "rejects private material instead of persisting it in a flow revision", %{
    tenant: tenant,
    options: options
  } do
    source = Map.put(flow_input(), :api_key, "must-not-be-stored")

    assert {:error, %Vxpipe.CallEngine.Error{code: :private_flow_material} = error} =
             Flows.save(tenant.key, source, options)

    assert error.details == %{
             "path" => ["api_key"],
             "reason" => "must not contain credentials or secrets"
           }

    nested =
      put_in(flow_input(), [:participants, "assistant", :tools], %{
        "lookup" => %{"options" => [%{"authorization" => "must-not-be-stored"}]}
      })

    assert {:error, %Vxpipe.CallEngine.Error{} = nested_error} =
             Flows.save(tenant.key, nested, options)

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

  test "SIP IDs bind to the exact tenant service on save and publish", %{
    tenant: tenant,
    options: options
  } do
    {repository, bindings} = Keyword.fetch!(options, :telephony_service_repository)
    login = Vxpipe.Calls.PublicId.uuid()
    other = Vxpipe.Calls.PublicId.uuid()

    configured = fn id ->
      snapshots =
        update_in(bindings, [{tenant.key, "primary-phone"}], fn snapshot ->
          service = struct!(snapshot.service, connection_type: "sip", sip_credential_id: id)
          %{snapshot | service: service}
        end)

      Keyword.put(options, :telephony_service_repository, {repository, snapshots})
    end

    flow =
      flow_input()
      |> put_in([:participants, "assistant", :transfers], ["phone-support"])
      |> put_in([:participants, "phone-support"], %{
        type: "human",
        connection: %{
          service: "primary-phone",
          sip_credential_id: login,
          mode: "dial",
          number: "+15550001001"
        }
      })

    assert {:ok, draft} = Flows.save(tenant.key, flow, configured.(login))

    assert draft.compiled_metadata["participants"]["phone-support"]["connection"][
             "sip_credential_id"
           ] == login

    for wrong <- [options, configured.(other), configured.(nil)] do
      assert {:error, %{code: :provider_credential_unavailable}} =
               Flows.save(tenant.key, flow, wrong)

      assert {:error, %{code: :provider_credential_unavailable}} =
               Flows.publish(tenant.key, draft.flow_id, draft.revision, wrong)
    end

    no_login =
      update_in(
        flow,
        [:participants, "phone-support", :connection],
        &Map.delete(&1, :sip_credential_id)
      )

    assert {:error, %{code: :provider_credential_unavailable}} =
             Flows.save(tenant.key, no_login, configured.(login))
  end

  test "keeps a SIP constraint in transfer metadata", %{
    tenant: tenant,
    options: options
  } do
    {repository, bindings} = Keyword.fetch!(options, :telephony_service_repository)

    bindings =
      update_in(bindings, [{tenant.key, "primary-phone"}], fn snapshot ->
        %{snapshot | service: %{snapshot.service | connection_type: "sip"}}
      end)

    options = Keyword.put(options, :telephony_service_repository, {repository, bindings})

    source =
      flow_input()
      |> put_in([:participants, "assistant", :transfers], ["phone-support"])
      |> put_in([:participants, "phone-support"], %{
        type: "human",
        connection: %{
          service: "primary-phone",
          connection_type: "sip",
          mode: "dial",
          number: "+15550001001"
        }
      })

    assert {:ok, draft} = Flows.save(tenant.key, source, options)

    assert %{
             "admission" => "transfer",
             "connection_type" => "sip",
             "mode" => "dial",
             "number" => "+15550001001",
             "service" => "primary-phone"
           } = draft.compiled_metadata["participants"]["phone-support"]["connection"]

    assert Enum.map(draft.routes, & &1.participant_ref) == ["caller"]
  end

  test "stores provider-neutral phone intent metadata without creating a web join route", %{
    tenant: tenant,
    options: options
  } do
    source =
      flow_input()
      |> put_in([:participants, "assistant", :transfers], ["phone-support"])
      |> put_in([:participants, "phone-support"], %{
        type: "human",
        connection: %{
          service: "primary-phone",
          mode: "dial",
          number: "+15550001001"
        }
      })

    assert {:ok, draft} = Flows.save(tenant.key, source, options)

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
      put_in(flow_input(), [:participants, "caller", :connection], %{
        service: "primary-phone",
        mode: "receive",
        admission: "start_call",
        number: "+15550001000"
      })

    assert {:ok, draft} = Flows.save(tenant.key, source, options)
    assert draft.routes == []

    assert [route] = draft.telephony_routes
    assert route.service == "primary-phone"
    assert route.number == "+15550001000"
    assert route.participant_ref == "caller"

    assert {:error, :route_unavailable} =
             Flows.resolve_telephony_route(
               {:tenant, tenant.key},
               "primary-phone",
               "+15550001000",
               options
             )

    assert {:ok, _published} =
             Flows.publish(tenant.key, draft.flow_id, draft.revision, options)

    assert {:ok, resolved} =
             Flows.resolve_telephony_route(
               {:tenant, tenant.key},
               "primary-phone",
               "+15550001000",
               options
             )

    assert resolved.flow_id == draft.flow_id
    assert resolved.flow_revision == draft.revision

    assert {:error, :invalid_telephony_route} =
             Flows.resolve_telephony_route(
               :application,
               "primary-phone",
               "+15550001000",
               options
             )

    assert {:ok, other_draft} = Flows.save(other_tenant.key, source, options)

    assert {:ok, _other_published} =
             Flows.publish(
               other_tenant.key,
               other_draft.flow_id,
               other_draft.revision,
               options
             )

    assert {:ok, ^resolved} =
             Flows.resolve_telephony_route(
               {:tenant, tenant.key},
               "primary-phone",
               "+15550001000",
               options
             )

    assert {:ok, other_resolved} =
             Flows.resolve_telephony_route(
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
      flow_input()
      |> Map.drop([:entry_caller, :entry_receiver, :incoming_call])
      |> Map.put(:schema_version, "20261128.01")
      |> Map.put(:outgoing_call, %{callee: "caller", handled_by: "assistant"})
      |> put_in([:participants, "caller", :connection], %{
        service: "primary-phone",
        mode: "dial",
        number: "+15550001000"
      })

    assert {:ok, draft} = Flows.save(tenant.key, source, options)
    assert draft.routes == []
    assert draft.telephony_routes == []
    assert draft.validation_errors == []
    assert draft.compiled_metadata["direction"] == "outgoing"
    assert draft.compiled_metadata["ring_timeout_ms"] == 30_000

    assert {:ok, published} =
             Flows.publish(tenant.key, draft.flow_id, draft.revision, options)

    assert published.routes == []
    assert published.telephony_routes == []
  end

  test "rejects a retired schema and prepares a call from a published current flow", %{
    tenant: tenant,
    options: options
  } do
    historical =
      flow_input()
      |> Map.put(:schema_version, "20261004.01")

    assert {:error, %Vxpipe.CallEngine.Error{details: %{"path" => ["schema_version"]}}} =
             Flows.save(tenant.key, historical, options)

    source =
      flow_input()
      |> Map.drop([:entry_caller, :entry_receiver])
      |> Map.put(:schema_version, "20261128.01")
      |> Map.put(:incoming_call, %{caller: "caller", handled_by: "assistant"})
      |> Map.put(:wait_sounds, nil)

    assert {:ok, modern} = Flows.save(tenant.key, source, options)
    assert {:ok, published} = Flows.publish(tenant.key, modern.flow_id, 1, options)
    assert {:ok, stored} = Flows.fetch(tenant.key, modern.flow_id, 1, options)
    assert stored.flow_definition["schema_version"] == "20261128.01"
    assert stored.flow_definition["incoming_call"] == %{"caller" => "caller", "handled_by" => "assistant"}

    assert [route] = published.routes
    assert {:ok, resolved} = Flows.resolve_route(tenant.key, route.key, options)
    assert resolved.flow_id == published.flow_id

    assert {:ok, prepared} = Vxpipe.Calls.PreparedCallFactory.build(published, %{}, :web, options)
    assert prepared.plan.direction == :incoming
  end

  test "preparation digest includes the outgoing deadline", %{tenant: tenant, options: options} do
    source =
      flow_input()
      |> Map.drop([:entry_caller, :entry_receiver, :incoming_call])
      |> Map.put(:schema_version, "20261128.01")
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

    assert {:ok, revision} = Flows.save(tenant.key, source, options)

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
      | flow_definition: put_in(revision.flow_definition, ["outgoing_call", "ring_timeout_ms"], 60_000)
    }

    assert {:ok, second} =
             Vxpipe.Calls.PreparedCallFactory.build(changed, %{}, :telephony, options)

    assert first.plan.direction == :outgoing
    assert first.plan.ring_timeout_ms == 5_000
    assert second.plan.ring_timeout_ms == 60_000
    refute first.plan_digest == second.plan_digest

    assert first.plan_digest ==
             :crypto.hash(:sha256, Vxpipe.Calls.TelephonyPlanEncoding.encode(first.plan))
  end

  test "operator read selects latest or historical source with current publication metadata", %{
    tenant: tenant,
    other_tenant: other,
    options: options
  } do
    authority = Vxpipe.Calls.InstallationOperator.authority()
    {:ok, first} = Flows.save(tenant.key, flow_input(), options)
    {:ok, _} = Flows.publish(tenant.key, first.flow_id, 1, options)

    {:ok, _} =
      Flows.save(
        tenant.key,
        Map.put(flow_input(), :name, "Next"),
        Keyword.put(options, :flow_id, first.flow_id)
      )

    assert {:ok, %{flow: latest, latest_revision: 2, published_revision: 1}} =
             Vxpipe.Calls.fetch_operator_flow(
               authority,
               tenant.key,
               first.flow_id,
               options
             )

    assert latest.revision == 2
    assert latest.flow_definition["name"] == "Next"

    assert {:ok, %{flow: historical, published_revision: 1}} =
             Vxpipe.Calls.fetch_operator_flow(
               authority,
               tenant.key,
               first.flow_id,
               Keyword.put(options, :revision, 1)
             )

    assert historical.source_digest == first.source_digest

    assert {:error, :not_found} =
             Vxpipe.Calls.fetch_operator_flow(
               authority,
               other.key,
               first.flow_id,
               options
             )

    assert {:error, :installation_operator_required} =
             Vxpipe.Calls.fetch_operator_flow(nil, tenant.key, first.flow_id, options)

    assert {:error, :invalid_request} =
             Vxpipe.Calls.fetch_operator_flow(
               authority,
               tenant.key,
               first.flow_id,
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

    {:ok, first} = Flows.save(tenant.key, flow_input(), options)

    assert {:ok, %{flow: ^first, latest_revision: 1, published_revision: nil}} =
             Vxpipe.Calls.fetch_operator_flow(
               authority,
               tenant.key,
               first.flow_id,
               options
             )

    {:ok, _} = Flows.publish(tenant.key, first.flow_id, 1, options)

    {:ok, second} =
      Flows.save(
        tenant.key,
        Map.put(flow_input(), :name, "Latest"),
        Keyword.put(options, :flow_id, first.flow_id)
      )

    assert {:ok, %{flow: ^second, latest_revision: 2, published_revision: 1}} =
             Vxpipe.Calls.fetch_operator_flow(
               authority,
               tenant.key,
               first.flow_id,
               options
             )

    assert {:ok, %{flow: historical, latest_revision: 2, published_revision: 1}} =
             Vxpipe.Calls.fetch_operator_flow(
               authority,
               tenant.key,
               first.flow_id,
               Keyword.put(options, :revision, 1)
             )

    assert historical.flow_definition == first.flow_definition
    assert historical.source_digest == first.source_digest

    assert {:error, :not_found} =
             Vxpipe.Calls.fetch_operator_flow(authority, tenant.key, "missing", options)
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
               Vxpipe.Calls.fetch_operator_flow(principal, key, "spec",
                 flow_repository: {__MODULE__, :must_not_call}
               )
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
      name: "Example",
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
          first_message: %{mode: "wait_for_input"},
          tools: %{},
          transfers: []
        }
      }
    }
  end

  def resolve(:destination, tenant, url) do
    {:ok, %{id: "crm", tenant: tenant, revision: 2, url: url}}
  end

  defp data_source do
    binding = %{
      type: "platform",
      tool: "data_request",
      settings: %{
        url: "https://example.com/crm",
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

  test "data requests require a working voice path at publication and startup", %{
    tenant: tenant,
    options: options
  } do
    options = Keyword.put(options, :data_destination_repository, {__MODULE__, :destination})

    native =
      put_in(data_source(), [:defaults], %{
        model_type: "speech_to_speech",
        capabilities: %{speech_to_speech: %{provider: "morse", model: "morse"}}
      })

    for {source, kind} <- [
          {data_source(), :text_to_speech},
          {data_source(), :model_inference},
          {native, :speech_to_speech}
        ] do
      missing = update_in(source, [:defaults, :capabilities], &Map.delete(&1, kind))
      assert {:ok, draft} = Flows.save(tenant.key, missing, options)

      assert {:error, {:flow_not_publishable, _}} =
               Flows.publish(tenant.key, draft.flow_id, draft.revision, options)

      assert {:ok, draft} = Flows.save(tenant.key, source, options)
      assert {:ok, live} = Flows.publish(tenant.key, draft.flow_id, draft.revision, options)
      published = %{live | publication: %{version: 1, revision: live.revision}}
      assert {:ok, call} = Vxpipe.Calls.PreparedCallFactory.build(published, %{}, :web, options)
      assert Vxpipe.CallEngine.DataRequest.Plan.valid?(call.plan)
      plan = call.plan

      broken =
        update_in(plan.participants["assistant"].capabilities, &Map.replace!(&1, kind, nil))

      refute Vxpipe.CallEngine.DataRequest.Plan.valid?(broken)

      assert {:error, %{code: :unsupported_call_plan}} =
               Vxpipe.CallEngine.PlanStartup.validate(broken, [])
    end
  end

  test "data requests pin the live publication and cannot be seeded or prepared from a preview",
       %{tenant: tenant, options: options} do
    options = Keyword.put(options, :data_destination_repository, {__MODULE__, :destination})

    source = data_source()

    assert {:ok, draft} = Flows.save(tenant.key, source, options)
    assert {:error, _} = Vxpipe.Calls.PreparedCallFactory.build(draft, %{}, :web, options)
    assert {:ok, live} = Flows.publish(tenant.key, draft.flow_id, draft.revision, options)
    published = %{live | publication: %{version: 7, revision: live.revision}}
    assert {:ok, call} = Vxpipe.Calls.PreparedCallFactory.build(published, %{}, :web, options)

    assert call.plan.data_requests["assistant"].flow == %{
             flow_id: draft.flow_id,
             name: "Example",
             published_version: 7
           }

    assert call.plan.data_requests["assistant"].destination.revision == 2
    assert {:ok, unnamed} = Flows.save(tenant.key, Map.delete(source, :name), options)
    assert {:error, _} = Flows.publish(tenant.key, unnamed.flow_id, unnamed.revision, options)
    original = call.plan.data_requests["assistant"]

    plan = call.plan

    for malformed <- [
          %{call.plan | call_variables: nil},
          update_in(plan.participants["assistant"], &%{&1 | variable_permissions: nil})
        ] do
      assert {:error, %{code: :unsupported_call_plan}} =
               Vxpipe.CallEngine.PlanStartup.validate(malformed, [])
    end

    for invalid <- [
          %{original | destination: %{original.destination | url: "https://example.com/other"}},
          %{original | destination: %{original.destination | tenant: "other"}},
          %{original | settings: %{original.settings | timeout_seconds: 0}},
          %{
            original
            | settings: %{
                original.settings
                | success_field: %{section: "absent", variable: "found"}
              }
          }
        ] do
      refute Vxpipe.CallEngine.DataRequest.Plan.valid?(%{
               call.plan
               | data_requests: %{"assistant" => invalid}
             })
    end

    assert {:error, _} =
             Vxpipe.Calls.PreparedCallFactory.build(
               published,
               %{"crm" => %{"found" => true}},
               :web,
               options
             )

    assert {:error, _} =
             Vxpipe.Calls.PreparedCallFactory.build(
               %{published | publication: %{version: 8, revision: 2}},
               %{},
               :web,
               options
             )

    assert {:error, _} =
             Vxpipe.CallEngine.PlanStartup.validate(%{call.plan | data_requests: %{}}, [])
  end

  test "a protected MCP registration retains the policy's key" do
    id = "50000002-0000-4000-8000-000000000002"
    old = "mcp_create_note_855e604a272c"

    tools = %{
      old => %{type: :mcp, integration: id, tool: "create_note", name: old},
      "data_request" => %{name: "data_request", settings: %{protected_tools: [old]}}
    }

    flow = %{
      participants: %{"a" => %{tools: tools, prompt_mentions: []}},
      tool_visibility: %{overrides: %{}}
    }

    {registered, _} =
      Vxpipe.Calls.SavedMCPToolNames.prepare_registration(flow, %{
        {id, "create_note"} => "notes__create_note"
      })

    assert Map.has_key?(registered.participants["a"].tools, old)
  end
end
