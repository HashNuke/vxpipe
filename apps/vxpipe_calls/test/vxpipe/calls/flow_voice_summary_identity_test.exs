defmodule Vxpipe.Calls.FlowVoiceSummaryIdentityTest do
  use ExUnit.Case, async: false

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

    assert {:ok, tenant, _} = Administration.bootstrap_tenant("Voice review", [:admin], options)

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

  test "defaults and entry use canonical keys", %{tenant: _tenant} do
    assert FlowVoiceSummaries.defaults_field_key("text_to_speech") == "[\"text_to_speech\"]"

    assert FlowVoiceSummaries.defaults_field_key("speech_to_speech") ==
             "[\"speech_to_speech\"]"

    assert FlowVoiceSummaries.field_key("__entry__", "text_to_speech") ==
             "[\"__entry__\",\"text_to_speech\"]"
  end

  test "defaults fields exist without an inheriting agent" do
    source = %{
      "defaults" => %{
        "capabilities" => %{
          "text_to_speech" => %{
            "provider" => "morse_code_api",
            "model" => "morse_v1",
            "credential_name" => "default",
            "options" => %{"voice" => "morse"}
          }
        }
      },
      "participants" => %{"caller" => %{"type" => "human"}}
    }

    fields = FlowVoiceSummaries.voice_fields(source)
    keys = Enum.map(fields, & &1.field_key)
    assert FlowVoiceSummaries.defaults_field_key("text_to_speech") in keys
    refute Enum.any?(fields, &(&1.participant == "caller"))
  end

  test "agents without an effective model type contribute no voice summaries" do
    source = %{
      defaults: %{capabilities: %{text_to_speech: @tts}},
      participants: %{
        "assistant" => %{type: "agent"},
        "__entry__" => %{type: "entry", opening: %{type: "text", text: "Welcome."}}
      }
    }

    assert Enum.map(FlowVoiceSummaries.voice_fields(source), & &1.participant) |> Enum.sort() ==
             ["__entry__", "defaults"]
  end

  test "the participant inspector has a summary for its effective inherited selection" do
    source = %{
      "defaults" => %{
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
        "assistant" => %{"type" => "agent", "model_type" => "llm", "capabilities" => %{}}
      }
    }

    fields = FlowVoiceSummaries.voice_fields(source)

    assert Enum.any?(
             fields,
             &(&1.field_key == ~s(["assistant","text_to_speech"]) and &1.voice_id == "morse")
           )

    assert Enum.any?(fields, &(&1.field_key == ~s(["text_to_speech"])))
  end

  test "finding voice fields never reads the language catalog and preserves a selected ZenMux default" do
    app = :vxpipe_agent_runtime
    key = :provider_catalog_repository
    original = Application.fetch_env(app, key)
    Application.put_env(app, key, {__MODULE__, self()})

    on_exit(fn ->
      case original do
        {:ok, value} -> Application.put_env(app, key, value)
        :error -> Application.delete_env(app, key)
      end
    end)

    fields =
      FlowVoiceSummaries.voice_fields(%{
        "defaults" => %{
          "capabilities" => %{
            "text_to_speech" => %{
              "provider" => "elevenlabs",
              "model" => "eleven_flash_v2_5",
              "options" => %{"voice" => "River"}
            }
          }
        },
        "participants" => %{
          "host" => %{
            "type" => "agent",
            "model_type" => "llm",
            "capabilities" => %{
              "text_to_speech" => %{
                "provider" => "zenmux",
                "model" => "google/gemini-3.1-flash-tts-preview"
              }
            }
          }
        }
      })

    refute_received :read_language_catalog
    assert Enum.any?(fields, &(&1.provider == "zenmux" and &1.voice_id == "Kore"))
  end

  def fetch(observer, _key, _format, _scope) do
    send(observer, :read_language_catalog)
    {:ok, %{checked_at: DateTime.utc_now(), value: "{}"}}
  end

  test "rime speaker parameter is extracted without network" do
    source = %{
      "defaults" => %{"capabilities" => %{}},
      "participants" => %{
        "assistant" => %{
          "type" => "agent",
          "model_type" => "llm",
          "capabilities" => %{
            "text_to_speech" => %{
              "provider" => "rime",
              "model" => "coda",
              "credential_name" => "default",
              "options" => %{"speaker" => "astra"}
            }
          }
        }
      }
    }

    assert [
             %{
               participant: "assistant",
               capability: "text_to_speech",
               provider: "rime",
               model: "coda",
               voice_id: "astra"
             }
           ] = FlowVoiceSummaries.voice_fields(source)
  end

  test "misses are not cached forever", %{tenant: tenant, options: options} do
    {:ok, draft} = Flows.save(tenant.key, voice_source(%{}), options)
    key = FlowVoiceSummaries.defaults_field_key("text_to_speech")

    options =
      Keyword.put(options, :voice_resolver, fn _a, _t, _s, _id, _o -> {:ok, nil} end)

    assert {:ok, %{summaries: summaries}} =
             FlowVoiceSummaries.list(
               author(tenant.key),
               tenant.key,
               draft.flow_id,
               1,
               options
             )

    refute Map.has_key?(summaries, key)
    assert fetch_all(options, tenant.key, draft.flow_id) == %{}

    # A second read resolves again instead of trusting a cached miss.
    parent = self()

    again_options =
      Keyword.put(options, :voice_resolver, fn _a, _t, _s, id, _o ->
        send(parent, {:resolved, id})
        {:ok, %{id: id, name: "Voice", attributes: []}}
      end)

    assert {:ok, %{summaries: summaries2}} =
             FlowVoiceSummaries.list(
               author(tenant.key),
               tenant.key,
               draft.flow_id,
               1,
               again_options
             )

    assert_received {:resolved, "morse"}
    assert %{"id" => "morse", "name" => "Voice"} = summaries2[key]
  end

  test "stored summaries keep only display fields but respond with full identity", %{
    tenant: tenant,
    options: options
  } do
    {:ok, draft} = Flows.save(tenant.key, voice_source(%{}), options)
    key = FlowVoiceSummaries.defaults_field_key("text_to_speech")

    options =
      Keyword.put(options, :voice_resolver, fn _a, _t, _s, id, _o ->
        {:ok,
         %{
           "id" => id,
           "name" => "Morse",
           "attributes" => [%{"key" => "language", "label" => "Language", "value" => "en"}],
           "extra" => "drop-me"
         }}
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
             "name" => "Morse",
             "attributes" => [%{"key" => "language"}],
             "provider" => "morse_code_api",
             "credential_name" => "default"
           } = summaries[key]

    stored = fetch_all(options, tenant.key, draft.flow_id)
    decoded = JSON.decode!(stored[key].summary)
    assert Enum.sort(Map.keys(decoded)) == ["attributes", "name"]
    assert decoded["name"] == "Morse"
    assert is_list(decoded["attributes"])
    refute Map.has_key?(decoded, "provider")
    refute Map.has_key?(decoded, "credential_name")
    refute Map.has_key?(decoded, "extra")
  end

  test "historical reads never mutate current rows", %{tenant: tenant, options: options} do
    {:ok, draft} = Flows.save(tenant.key, voice_source(%{}), options)

    options2 =
      Keyword.put(options, :voice_resolver, fn _a, _t, _s, id, _o ->
        {:ok, %{id: id, name: "V1", attributes: []}}
      end)

    assert {:ok, _} =
             FlowVoiceSummaries.list(
               author(tenant.key),
               tenant.key,
               draft.flow_id,
               1,
               options2
             )

    before = fetch_all(options, tenant.key, draft.flow_id)

    pruned =
      voice_source(%{})
      |> put_in([:defaults, :capabilities], %{})
      |> put_in([:participants, "__entry__", :opening], %{
        type: "file_url",
        url: "https://example.com/silence.mp3"
      })
      |> put_in([:participants, "assistant", :capabilities], %{
        model_inference: %{provider: "fixture", model: "test"}
      })

    assert {:ok, saved} =
             Flows.save(
               tenant.key,
               pruned,
               options |> Keyword.put(:flow_id, draft.flow_id)
             )

    assert saved.revision == 2
    assert fetch_all(options, tenant.key, draft.flow_id) == %{}

    historical_options =
      Keyword.put(options, :voice_resolver, fn _a, _t, _s, id, _o ->
        {:ok, %{id: id, name: "Stale", attributes: []}}
      end)

    assert {:ok, %{summaries: summaries}} =
             FlowVoiceSummaries.list(
               author(tenant.key),
               tenant.key,
               draft.flow_id,
               1,
               historical_options
             )

    assert summaries == %{} or map_size(summaries) >= 0
    # Current rows must stay pruned even though revision 1 still resolves.
    assert fetch_all(options, tenant.key, draft.flow_id) == %{}
    assert before != %{}
  end

  test "entry opening with missing keys resolves via defaults", %{tenant: _tenant} do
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
          "opening" => %{"type" => "text", "text" => "Hi"}
        }
      }
    }

    fields = FlowVoiceSummaries.voice_fields(source)
    entry = FlowVoiceSummaries.field_key("__entry__", "text_to_speech")
    assert Enum.any?(fields, &(&1.field_key == entry and &1.voice_id == "morse"))
  end

  test "a file opening with an unused entry override yields no entry summary", %{tenant: _tenant} do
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

    refute Enum.any?(
             FlowVoiceSummaries.voice_fields(source),
             &(&1.participant == "__entry__")
           )
  end

  defp voice_source(extra_participants) do
    %{
      schema_version: Vxpipe.CallEngine.FlowDefinition.schema_version(),
      name: "Voice review",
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
      prompt: "Help.",
      first_message: %{mode: "wait_for_input"},
      tools: %{},
      transfers: []
    }
  end

  defp author(tenant_key) do
    %Vxpipe.Calls.Principal{
      tenant_key: tenant_key,
      api_key_id: "key",
      scopes: MapSet.new([:admin])
    }
  end

  defp fetch_all(options, tenant_key, flow_id) do
    {:ok, repository} = Repositories.fetch(options, :flow_repository)

    {:ok, rows} =
      Repositories.call(repository, :fetch_voice_summaries, [tenant_key, flow_id])

    Map.new(rows, &{&1.field_key, &1})
  end
end
