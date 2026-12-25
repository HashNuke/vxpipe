defmodule Vxpipe.Calls.FlowVoiceSummariesTest do
  use ExUnit.Case, async: true

  alias Vxpipe.Calls.{Administration, FlowVoiceSummaries, Flows, Repositories}
  alias Vxpipe.Calls.TestMemoryRepository

  @tts %{
    provider: "morse_code_api",
    model: "morse_v1",
    credential_name: "default",
    options: %{voice: "morse", sample_rate: 16_000}
  }

  setup do
    repository = start_supervised!(TestMemoryRepository)

    options = [
      credential_repository: TestMemoryRepository.credential_repository(repository),
      flow_repository: TestMemoryRepository.flow_repository(repository),
      registries: %{host_tools: %{}}
    ]

    assert {:ok, tenant, _issued} =
             Administration.bootstrap_tenant("Voice summaries", [:admin], options)

    options =
      Keyword.put(
        options,
        :telephony_service_repository,
        Vxpipe.Calls.TestTelephonyServiceRepository.repository([tenant])
      )

    options =
      Keyword.put(options, :provider_credential_repository, {__MODULE__, :voice_credentials})

    [tenant: tenant, repository: repository, options: options]
  end

  def resolve(:voice_credentials, tenant_key, "morse_code_api", "default") do
    {:ok,
     %Vxpipe.Calls.ResolvedProviderCredential{
       credential: %Vxpipe.Calls.ProviderCredential{
         id: "voice-credential",
         tenant_key: tenant_key,
         owner: {:tenant, tenant_key},
         provider: "morse_code_api",
         name: "default",
         auth_kind: "api_key"
       },
       payload: %{"api_key" => "synthetic-voice"}
     }}
  end

  def resolve(_context, _tenant, _provider, _name), do: {:error, :not_found}
  def with_active(_context, _tenant_key, _requirements, operation), do: operation.()

  test "voice fields cover participant, defaults and entry opening voices" do
    source = %{
      "defaults" => %{
        "model_type" => "llm",
        "capabilities" => %{
          "text_to_speech" => %{
            "provider" => "morse_code_api",
            "model" => "morse_v1",
            "credential_name" => "default",
            "options" => %{"voice" => "morse"}
          },
          "speech_to_speech" => %{
            "provider" => "google",
            "model" => "gemini-2.5-flash",
            "credential_name" => "speech",
            "options" => %{"voice" => "Kore"}
          }
        }
      },
      "participants" => %{
        "caller" => %{"type" => "human"},
        "assistant" => %{
          "type" => "agent",
          "capabilities" => %{
            "text_to_speech" => %{
              "provider" => "morse_code_api",
              "model" => "morse_v1",
              "credential_name" => "default",
              "options" => %{"voice" => "morse"}
            },
            "speech_to_speech" => %{
              "provider" => "google",
              "model" => "gemini-2.5-flash",
              "credential_name" => "speech",
              "options" => %{"voice" => "Kore"}
            }
          }
        },
        "__entry__" => %{
          "type" => "entry",
          "opening" => %{"type" => "text", "text" => "Welcome."}
        }
      }
    }

    explicit = put_in(source, ["participants", "assistant", "model_type"], "speech_to_speech")
    fields = FlowVoiceSummaries.voice_fields(explicit)

    refute Enum.any?(
             fields,
             &(&1.participant == "assistant" and &1.capability == "text_to_speech")
           )

    assert FlowVoiceSummaries.voice_fields(source) == [
             %{
               field_key: FlowVoiceSummaries.field_key("assistant", "text_to_speech"),
               participant: "assistant",
               capability: "text_to_speech",
               provider: "morse_code_api",
               credential_name: "default",
               model: "morse_v1",
               voice_id: "morse"
             },
             %{
               field_key: FlowVoiceSummaries.defaults_field_key("text_to_speech"),
               participant: "defaults",
               capability: "text_to_speech",
               provider: "morse_code_api",
               credential_name: "default",
               model: "morse_v1",
               voice_id: "morse"
             },
             %{
               field_key: FlowVoiceSummaries.defaults_field_key("speech_to_speech"),
               participant: "defaults",
               capability: "speech_to_speech",
               provider: "google",
               credential_name: "speech",
               model: "gemini-2.5-flash",
               voice_id: "Kore"
             },
             %{
               field_key: FlowVoiceSummaries.field_key("__entry__", "text_to_speech"),
               participant: "__entry__",
               capability: "text_to_speech",
               provider: "morse_code_api",
               credential_name: "default",
               model: "morse_v1",
               voice_id: "morse"
             }
           ]
  end

  test "entry opening inherits the call voice but an override wins" do
    call_voice = %{
      "provider" => "morse_code_api",
      "model" => "morse_v1",
      "credential_name" => "default",
      "options" => %{"voice" => "morse"}
    }

    override_voice = %{
      "provider" => "morse_code_api",
      "model" => "morse_v1",
      "credential_name" => "default",
      "options" => %{"voice" => "custom"}
    }

    inherited_source = %{
      "defaults" => %{
        "model_type" => "llm",
        "capabilities" => %{"text_to_speech" => call_voice}
      },
      "participants" => %{
        "__entry__" => %{
          "type" => "entry",
          "opening" => %{"type" => "text", "text" => "Welcome."}
        }
      }
    }

    assert [%{participant: "__entry__", voice_id: "morse"}] =
             Enum.filter(
               FlowVoiceSummaries.voice_fields(inherited_source),
               &(&1.participant == "__entry__")
             )

    overridden_source =
      put_in(inherited_source, ["participants", "__entry__", "capabilities"], %{
        "text_to_speech" => override_voice
      })

    assert [%{participant: "__entry__", voice_id: "custom"}] =
             Enum.filter(
               FlowVoiceSummaries.voice_fields(overridden_source),
               &(&1.participant == "__entry__")
             )
  end

  test "a file opening with an unused entry override yields no entry summary" do
    source = %{
      "defaults" => %{
        "model_type" => "llm",
        "capabilities" => %{
          "text_to_speech" => %{
            "provider" => "morse_code_api",
            "model" => "morse_v1",
            "credential_name" => "default",
            "options" => %{"voice" => "morse"}
          }
        }
      },
      "participants" => %{
        "__entry__" => %{
          "type" => "entry",
          "opening" => %{"type" => "file_url", "url" => "https://example.com/opening.mp3"},
          "capabilities" => %{
            "text_to_speech" => %{
              "provider" => "morse_code_api",
              "model" => "morse_v1",
              "credential_name" => "default",
              "options" => %{"voice" => "unused"}
            }
          }
        }
      }
    }

    fields = FlowVoiceSummaries.voice_fields(source)

    refute Enum.any?(fields, &(&1.participant == "__entry__"))
    assert Enum.any?(fields, &(&1.participant == "defaults"))
  end

  test "stored summaries are returned without resolving", %{tenant: tenant, options: options} do
    {:ok, draft} = Flows.save(tenant.key, voice_source(%{}), options)

    for field <- FlowVoiceSummaries.voice_fields(draft.flow_definition) do
      :ok =
        upsert(options, tenant.key, draft.flow_id, field.field_key, field.voice_id, %{
          "id" => field.voice_id,
          "name" => "Stored",
          "attributes" => []
        })
    end

    options =
      Keyword.put(options, :voice_resolver, fn _authority, _tenant, _scope, _id, _options ->
        flunk("missed cache")
      end)

    assert {:ok, %{summaries: summaries}} =
             FlowVoiceSummaries.list(
               author(tenant.key),
               tenant.key,
               draft.flow_id,
               1,
               options
             )

    key = FlowVoiceSummaries.field_key("assistant", "text_to_speech")
    assert %{"id" => "morse", "name" => "Stored"} = summaries[key]

    defaults = FlowVoiceSummaries.defaults_field_key("text_to_speech")
    assert %{"id" => "morse", "name" => "Stored"} = summaries[defaults]

    entry = FlowVoiceSummaries.field_key("__entry__", "text_to_speech")
    assert %{"id" => "morse", "name" => "Stored"} = summaries[entry]
  end

  test "a miss resolves through the voice path and upserts", %{tenant: tenant, options: options} do
    {:ok, draft} = Flows.save(tenant.key, voice_source(%{}), options)
    key = FlowVoiceSummaries.field_key("assistant", "text_to_speech")
    entry = FlowVoiceSummaries.field_key("__entry__", "text_to_speech")

    options =
      Keyword.put(options, :voice_resolver, fn _authority, _tenant, scope, voice_id, _options ->
        send(self(), {:resolved, scope, voice_id})
        {:ok, %{id: voice_id, name: "Voice " <> voice_id, attributes: []}}
      end)

    assert {:ok, %{summaries: summaries}} =
             FlowVoiceSummaries.list(
               author(tenant.key),
               tenant.key,
               draft.flow_id,
               1,
               options
             )

    assert %{
             "id" => "morse",
             "name" => "Voice morse",
             "provider" => "morse_code_api",
             "credential_name" => "default"
           } =
             summaries[key]

    assert %{"id" => "morse", "name" => "Voice morse"} = summaries[entry]

    defaults = FlowVoiceSummaries.defaults_field_key("text_to_speech")
    assert %{"id" => "morse", "name" => "Voice morse"} = summaries[defaults]
    assert_received {:resolved, %{provider: "morse_code_api"}, "morse"}

    stored = fetch_all(options, tenant.key, draft.flow_id)
    assert %{^key => %{voice_id: "morse"}} = stored
    assert %{^entry => %{voice_id: "morse"}} = stored
    assert %{^defaults => %{voice_id: "morse"}} = stored
  end

  test "a mismatched row is resolved again and overwritten", %{tenant: tenant, options: options} do
    {:ok, draft} = Flows.save(tenant.key, voice_source(%{}), options)
    key = FlowVoiceSummaries.field_key("assistant", "text_to_speech")

    :ok =
      upsert(options, tenant.key, draft.flow_id, key, "stale", %{
        "id" => "stale",
        "name" => "Stale",
        "attributes" => []
      })

    options =
      Keyword.put(options, :voice_resolver, fn _authority, _tenant, _scope, voice_id, _options ->
        {:ok, %{id: voice_id, name: "Fresh", attributes: []}}
      end)

    assert {:ok, %{summaries: summaries}} =
             FlowVoiceSummaries.list(
               author(tenant.key),
               tenant.key,
               draft.flow_id,
               1,
               options
             )

    assert %{"id" => "morse", "name" => "Fresh"} = summaries[key]

    assert %{
             ^key => %{
               provider: "morse_code_api",
               credential_name: "default",
               voice_id: "morse",
               summary: summary
             }
           } =
             fetch_all(options, tenant.key, draft.flow_id)

    assert %{"name" => "Fresh", "attributes" => []} ==
             JSON.decode!(summary)
  end

  test "an unresolvable voice is omitted without caching the miss", %{
    tenant: tenant,
    options: options
  } do
    {:ok, draft} = Flows.save(tenant.key, voice_source(%{}), options)
    key = FlowVoiceSummaries.field_key("assistant", "text_to_speech")

    options =
      Keyword.put(options, :voice_resolver, fn _authority, _tenant, _scope, _id, _options ->
        {:ok, nil}
      end)

    assert {:ok, %{summaries: summaries}} =
             FlowVoiceSummaries.list(
               author(tenant.key),
               tenant.key,
               draft.flow_id,
               1,
               options
             )

    refute Map.has_key?(summaries, key)
    refute Map.has_key?(fetch_all(options, tenant.key, draft.flow_id), key)

    resolved =
      Keyword.put(options, :voice_resolver, fn _authority, _tenant, _scope, voice_id, _options ->
        {:ok, %{id: voice_id, name: "Late", attributes: []}}
      end)

    assert {:ok, %{summaries: again}} =
             FlowVoiceSummaries.list(
               author(tenant.key),
               tenant.key,
               draft.flow_id,
               1,
               resolved
             )

    assert %{"id" => "morse", "name" => "Late"} = again[key]
  end

  test "an unpresentable voice is omitted without upserting", %{tenant: tenant, options: options} do
    {:ok, draft} = Flows.save(tenant.key, voice_source(%{}), options)
    key = FlowVoiceSummaries.field_key("assistant", "text_to_speech")

    options =
      Keyword.put(options, :voice_resolver, fn _authority, _tenant, _scope, voice_id, _options ->
        {:ok, %{"id" => voice_id}}
      end)

    assert {:ok, %{summaries: summaries}} =
             FlowVoiceSummaries.list(
               author(tenant.key),
               tenant.key,
               draft.flow_id,
               1,
               options
             )

    refute Map.has_key?(summaries, key)
    refute Map.has_key?(fetch_all(options, tenant.key, draft.flow_id), key)
  end

  test "a resolver failure omits the field without upserting", %{tenant: tenant, options: options} do
    {:ok, draft} = Flows.save(tenant.key, voice_source(%{}), options)

    options =
      Keyword.put(options, :voice_resolver, fn _authority, _tenant, _scope, _id, _options ->
        {:error, :voice_catalog_unavailable}
      end)

    assert {:ok, %{summaries: summaries}} =
             FlowVoiceSummaries.list(
               author(tenant.key),
               tenant.key,
               draft.flow_id,
               1,
               options
             )

    assert summaries == %{}
    assert fetch_all(options, tenant.key, draft.flow_id) == %{}
  end

  test "other tenants and missing readers are rejected before any resolve", %{
    tenant: tenant,
    options: options
  } do
    {:ok, draft} = Flows.save(tenant.key, voice_source(%{}), options)

    options =
      Keyword.put(options, :voice_resolver, fn _authority, _tenant, _scope, _id, _options ->
        flunk("missed cache")
      end)

    assert {:error, :not_found} =
             FlowVoiceSummaries.list(
               author("BBBBBBBBBBBBBBBB"),
               "BBBBBBBBBBBBBBBB",
               draft.flow_id,
               1,
               options
             )

    assert {:error, :insufficient_scope} =
             FlowVoiceSummaries.list(
               %{author(tenant.key) | scopes: MapSet.new([:calls])},
               tenant.key,
               draft.flow_id,
               1,
               options
             )
  end

  test "saving makes no provider calls and prunes rows for removed fields", %{
    tenant: tenant,
    options: options
  } do
    {:ok, draft} = Flows.save(tenant.key, voice_source(%{}), options)
    tts = FlowVoiceSummaries.field_key("assistant", "text_to_speech")
    entry = FlowVoiceSummaries.field_key("__entry__", "text_to_speech")
    :ok = upsert(options, tenant.key, draft.flow_id, tts, "morse", %{"id" => "morse"})
    :ok = upsert(options, tenant.key, draft.flow_id, entry, "morse", %{"id" => "morse"})

    flunking =
      Keyword.put(options, :voice_resolver, fn _authority, _tenant, _scope, _id, _options ->
        flunk("missed cache")
      end)

    source =
      voice_source(%{})
      |> put_in([:defaults, :capabilities], %{})
      |> put_in([:participants, "__entry__", :opening], %{
        type: "file_url",
        url: "https://example.com/silence.mp3"
      })

    source =
      put_in(source, [:participants, "assistant", :capabilities], %{
        model_inference: %{provider: "fixture", model: "test"}
      })

    assert {:ok, saved} =
             Flows.save(
               tenant.key,
               source,
               flunking |> Keyword.put(:flow_id, draft.flow_id)
             )

    assert saved.revision == 2
    assert fetch_all(options, tenant.key, draft.flow_id) == %{}
  end

  test "renaming a participant moves its summaries with no lookup and no orphan", %{
    tenant: tenant,
    options: options
  } do
    source = voice_source(%{"helper" => agent()})
    {:ok, draft} = Flows.save(tenant.key, source, options)

    tts = fn name -> FlowVoiceSummaries.field_key(name, "text_to_speech") end

    :ok =
      upsert(options, tenant.key, draft.flow_id, tts.("assistant"), "morse", %{
        "id" => "morse"
      })

    :ok =
      upsert(options, tenant.key, draft.flow_id, tts.("helper"), "morse", %{"id" => "morse"})

    renamed =
      update_in(source, [:participants], fn participants ->
        participants |> Map.put("aide", participants["helper"]) |> Map.delete("helper")
      end)

    flunking =
      Keyword.put(options, :voice_resolver, fn _authority, _tenant, _scope, _id, _options ->
        flunk("missed cache")
      end)

    assert {:ok, saved} =
             Flows.save(
               tenant.key,
               renamed,
               flunking
               |> Keyword.put(:flow_id, draft.flow_id)
               |> Keyword.put(:participant_renames, %{"helper" => "aide"})
             )

    assert saved.revision == 2
    stored = fetch_all(options, tenant.key, draft.flow_id)
    assert %{voice_id: "morse"} = stored[tts.("assistant")]
    assert %{voice_id: "morse"} = stored[tts.("aide")]
    refute Map.has_key?(stored, tts.("helper"))
  end

  test "a swapped rename keeps each summary under its new key", %{
    tenant: tenant,
    options: options
  } do
    source = voice_source(%{"bravo" => agent()})
    source = put_in(source, [:participants, "alpha"], source.participants["assistant"])
    source = update_in(source, [:participants], &Map.delete(&1, "assistant"))
    source = put_in(source, [:incoming_call, :handled_by], "alpha")
    {:ok, draft} = Flows.save(tenant.key, source, options)

    tts = fn name -> FlowVoiceSummaries.field_key(name, "text_to_speech") end

    :ok =
      upsert(options, tenant.key, draft.flow_id, tts.("alpha"), "morse", %{
        "id" => "alpha-voice"
      })

    :ok =
      upsert(options, tenant.key, draft.flow_id, tts.("bravo"), "morse", %{
        "id" => "bravo-voice"
      })

    flunking =
      Keyword.put(options, :voice_resolver, fn _authority, _tenant, _scope, _id, _options ->
        flunk("missed cache")
      end)

    assert {:ok, _} =
             Flows.save(
               tenant.key,
               source,
               flunking
               |> Keyword.put(:flow_id, draft.flow_id)
               |> Keyword.put(:participant_renames, %{"alpha" => "bravo", "bravo" => "alpha"})
             )

    stored = fetch_all(options, tenant.key, draft.flow_id)
    assert %{summary: alpha} = stored[tts.("alpha")]
    assert %{summary: bravo} = stored[tts.("bravo")]
    assert JSON.decode!(alpha)["id"] == "bravo-voice"
    assert JSON.decode!(bravo)["id"] == "alpha-voice"
  end

  test "transfer-admitted human inherits the call briefing voice" do
    source = %{
      "defaults" => %{
        "model_type" => "llm",
        "capabilities" => %{
          "text_to_speech" => %{
            "provider" => "morse_code_api",
            "model" => "morse_v1",
            "credential_name" => "default",
            "options" => %{"voice" => "morse"}
          }
        }
      },
      "incoming_call" => %{"caller" => "caller", "handled_by" => "assistant"},
      "participants" => %{
        "caller" => %{"type" => "human"},
        "assistant" => %{"type" => "agent", "model_type" => "llm"},
        "specialist" => %{
          "type" => "human",
          "connection" => %{"service" => "web", "mode" => "receive", "admission" => "transfer"}
        }
      }
    }

    fields = FlowVoiceSummaries.voice_fields(source)

    assert %{
             field_key: key,
             participant: "specialist",
             capability: "text_to_speech",
             provider: "morse_code_api",
             voice_id: "morse"
           } = Enum.find(fields, &(&1.participant == "specialist"))

    assert key == FlowVoiceSummaries.field_key("specialist", "text_to_speech")
    refute Enum.any?(fields, &(&1.participant == "caller"))
  end

  test "transfer-admitted human override resolves instead of the call voice" do
    source = %{
      "defaults" => %{
        "model_type" => "llm",
        "capabilities" => %{
          "text_to_speech" => %{
            "provider" => "morse_code_api",
            "model" => "morse_v1",
            "options" => %{"voice" => "morse"}
          }
        }
      },
      "incoming_call" => %{"caller" => "caller", "handled_by" => "assistant"},
      "participants" => %{
        "caller" => %{"type" => "human"},
        "assistant" => %{"type" => "agent", "model_type" => "llm"},
        "specialist" => %{
          "type" => "human",
          "connection" => %{"service" => "web", "mode" => "receive", "admission" => "transfer"},
          "capabilities" => %{
            "text_to_speech" => %{
              "provider" => "morse_code_api",
              "model" => "morse_v1",
              "options" => %{"voice" => "custom"}
            }
          }
        }
      }
    }

    fields = FlowVoiceSummaries.voice_fields(source)

    assert %{participant: "specialist", voice_id: "custom"} =
             Enum.find(fields, &(&1.participant == "specialist"))
  end

  test "initial caller and outgoing callee get no briefing voice field" do
    incoming = %{
      "defaults" => %{
        "capabilities" => %{
          "text_to_speech" => %{
            "provider" => "morse_code_api",
            "model" => "morse_v1",
            "options" => %{"voice" => "morse"}
          }
        }
      },
      "incoming_call" => %{"caller" => "caller", "handled_by" => "assistant"},
      "participants" => %{
        "caller" => %{
          "type" => "human",
          "connection" => %{"service" => "web", "mode" => "receive", "admission" => "start_call"}
        },
        "assistant" => %{"type" => "agent", "model_type" => "llm"}
      }
    }

    refute Enum.any?(FlowVoiceSummaries.voice_fields(incoming), &(&1.participant == "caller"))

    outgoing = %{
      "defaults" => %{
        "capabilities" => %{
          "text_to_speech" => %{
            "provider" => "morse_code_api",
            "model" => "morse_v1",
            "options" => %{"voice" => "morse"}
          }
        }
      },
      "outgoing_call" => %{"callee" => "callee", "handled_by" => "assistant"},
      "participants" => %{
        "callee" => %{
          "type" => "human",
          "connection" => %{"service" => "phone", "mode" => "dial"}
        },
        "assistant" => %{"type" => "agent", "model_type" => "llm"}
      }
    }

    refute Enum.any?(FlowVoiceSummaries.voice_fields(outgoing), &(&1.participant == "callee"))
  end

  test "deleting a participant prunes its summaries", %{tenant: tenant, options: options} do
    source = voice_source(%{"helper" => agent()})
    {:ok, draft} = Flows.save(tenant.key, source, options)

    tts = fn name -> FlowVoiceSummaries.field_key(name, "text_to_speech") end

    :ok =
      upsert(options, tenant.key, draft.flow_id, tts.("helper"), "morse", %{"id" => "morse"})

    :ok =
      upsert(options, tenant.key, draft.flow_id, tts.("assistant"), "morse", %{
        "id" => "morse"
      })

    pruned = update_in(source, [:participants], &Map.delete(&1, "helper"))

    flunking =
      Keyword.put(options, :voice_resolver, fn _authority, _tenant, _scope, _id, _options ->
        flunk("missed cache")
      end)

    assert {:ok, saved} =
             Flows.save(
               tenant.key,
               pruned,
               flunking |> Keyword.put(:flow_id, draft.flow_id)
             )

    assert saved.revision == 2
    stored = fetch_all(options, tenant.key, draft.flow_id)
    assert Map.keys(stored) -- [tts.("helper")] == Map.keys(stored)
    assert %{voice_id: "morse"} = stored[tts.("assistant")]
  end

  defp voice_source(extra_participants) do
    %{
      schema_version: Vxpipe.CallEngine.FlowDefinition.schema_version(),
      name: "Voice summaries",
      incoming_call: %{caller: "caller", handled_by: "assistant"},
      defaults: %{
        model_type: "llm",
        capabilities: %{
          model_inference: %{provider: "fixture", model: "test"},
          text_to_speech: @tts
        }
      },
      participants:
        Map.merge(
          %{
            "__entry__" => %{type: "entry", opening: %{type: "text", text: "Welcome."}},
            "caller" => %{
              type: "human",
              connection: %{service: "web", mode: "receive", admission: "start_call"}
            },
            "assistant" => agent()
          },
          extra_participants
        )
    }
  end

  defp agent do
    %{
      type: "agent",
      prompt: "Help the caller.",
      first_message: %{mode: "wait_for_input"},
      tools: %{},
      transfers: [],
      capabilities: %{text_to_speech: @tts}
    }
  end

  defp author(tenant_key) do
    %Vxpipe.Calls.Principal{
      tenant_key: tenant_key,
      api_key_id: "key",
      scopes: MapSet.new([:admin])
    }
  end

  defp upsert(options, tenant_key, flow_id, field_key, voice_id, voice) do
    {:ok, repository} = Repositories.fetch(options, :flow_repository)
    {:ok, next} = Repositories.call(repository, :next_revision, [tenant_key, flow_id])

    :ok =
      Repositories.call(repository, :upsert_voice_summary, [
        tenant_key,
        flow_id,
        next - 1,
        %{
          field_key: field_key,
          provider: "morse_code_api",
          credential_name: "default",
          voice_id: voice_id,
          summary: JSON.encode!(voice),
          updated_at: DateTime.utc_now()
        }
      ])
  end

  defp fetch_all(options, tenant_key, flow_id) do
    {:ok, repository} = Repositories.fetch(options, :flow_repository)

    {:ok, rows} =
      Repositories.call(repository, :fetch_voice_summaries, [tenant_key, flow_id])

    Map.new(rows, &{&1.field_key, &1})
  end
end
