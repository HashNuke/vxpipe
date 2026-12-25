defmodule Vxpipe.Calls.FlowVoiceSummariesEffectivePathTest do
  use ExUnit.Case, async: true

  alias Vxpipe.Calls.FlowVoiceSummaries

  @tts %{
    "provider" => "morse_code_api",
    "model" => "morse_v1",
    "credential_name" => "default",
    "options" => %{"voice" => "morse"}
  }

  @sts %{
    "provider" => "google",
    "model" => "gemini-2.5-flash",
    "credential_name" => "speech",
    "options" => %{"voice" => "Kore"}
  }

  test "inheriting agents resolve only the effective path while defaults show both" do
    source = %{
      "defaults" => %{
        "model_type" => "llm",
        "capabilities" => %{
          "text_to_speech" => @tts,
          "speech_to_speech" => @sts
        }
      },
      "participants" => %{
        "assistant" => %{
          "type" => "agent",
          "capabilities" => %{
            "text_to_speech" => @tts,
            "speech_to_speech" => @sts
          }
        }
      }
    }

    fields = FlowVoiceSummaries.voice_fields(source)
    by_key = Map.new(fields, &{&1.field_key, &1})

    assert Map.has_key?(by_key, FlowVoiceSummaries.field_key("assistant", "text_to_speech"))
    refute Map.has_key?(by_key, FlowVoiceSummaries.field_key("assistant", "speech_to_speech"))

    assert Map.has_key?(by_key, FlowVoiceSummaries.defaults_field_key("text_to_speech"))
    assert Map.has_key?(by_key, FlowVoiceSummaries.defaults_field_key("speech_to_speech"))
  end

  test "inheriting agents resolve only STS when the call default is native" do
    source = %{
      "defaults" => %{
        "model_type" => "speech_to_speech",
        "capabilities" => %{
          "text_to_speech" => @tts,
          "speech_to_speech" => @sts
        }
      },
      "participants" => %{
        "assistant" => %{
          "type" => "agent",
          "capabilities" => %{
            "text_to_speech" => @tts,
            "speech_to_speech" => @sts
          }
        }
      }
    }

    fields = FlowVoiceSummaries.voice_fields(source)
    by_key = Map.new(fields, &{&1.field_key, &1})

    refute Map.has_key?(by_key, FlowVoiceSummaries.field_key("assistant", "text_to_speech"))
    assert Map.has_key?(by_key, FlowVoiceSummaries.field_key("assistant", "speech_to_speech"))
  end

  test "credential-scoped lookup survives mode switches and round-trips (A24)" do
    alias Vxpipe.Calls.{Administration, Flows}
    alias Vxpipe.Calls.TestMemoryRepository

    repository = start_supervised!(TestMemoryRepository)

    options = [
      credential_repository: TestMemoryRepository.credential_repository(repository),
      flow_repository: TestMemoryRepository.flow_repository(repository),
      registries: %{host_tools: %{}}
    ]

    assert {:ok, tenant, _} = Administration.bootstrap_tenant("Voice A24", [:admin], options)

    options =
      options
      |> Keyword.put(
        :telephony_service_repository,
        Vxpipe.Calls.TestTelephonyServiceRepository.repository([tenant])
      )
      |> Keyword.put(:provider_credential_repository, {__MODULE__, :a24_credentials})

    tts_defaults = %{
      provider: "deepgram",
      model: "flux",
      credential_name: "office",
      options: %{voice: "haley"}
    }

    tts_override = %{
      provider: "deepgram",
      model: "flux",
      credential_name: "distinct",
      options: %{voice: "distinct"}
    }

    sts_defaults = %{
      provider: "google",
      model: "gemini-3.8-live",
      credential_name: "speech",
      options: %{voice: "Kore"}
    }

    base = %{
      schema_version: Vxpipe.CallEngine.FlowDefinition.schema_version(),
      name: "Voice A24",
      incoming_call: %{caller: "caller", handled_by: "assistant"},
      defaults: %{
        model_type: "llm",
        capabilities: %{
          model_inference: %{provider: "fixture", model: "test"},
          text_to_speech: tts_defaults,
          speech_to_speech: sts_defaults,
          speech_to_text: %{provider: "morse", model: "morse"}
        }
      },
      participants: %{
        "caller" => %{
          type: "human",
          connection: %{service: "web", mode: "receive", admission: "start_call"}
        },
        "assistant" => %{
          type: "agent",
          prompt: "Help.",
          first_message: %{mode: "wait_for_input"},
          tools: %{},
          transfers: [],
          capabilities: %{text_to_speech: tts_override}
        }
      }
    }

    assert {:ok, draft} = Flows.save(tenant.key, base, options)
    assert {:ok, reloaded} = Flows.fetch(tenant.key, draft.flow_id, 1, options)

    assert FlowVoiceSummaries.voice_fields(reloaded.flow_definition) ==
             FlowVoiceSummaries.voice_fields(base)

    json = JSON.encode!(base)
    assert {:ok, decoded} = JSON.decode(json)
    assert FlowVoiceSummaries.voice_fields(decoded) == FlowVoiceSummaries.voice_fields(base)

    fields = FlowVoiceSummaries.voice_fields(base) |> Map.new(&{&1.field_key, &1})

    assert fields[FlowVoiceSummaries.field_key("assistant", "text_to_speech")].credential_name ==
             "distinct"

    assert fields[FlowVoiceSummaries.field_key("assistant", "text_to_speech")].voice_id ==
             "distinct"

    refute Map.has_key?(fields, FlowVoiceSummaries.field_key("assistant", "speech_to_speech"))

    resolver = fn _authority, _tenant, scope, voice_id, _opts ->
      send(self(), {:a24_scope, scope, voice_id})

      {:ok, %{id: voice_id, name: "Voice #{voice_id} (#{scope.credential_name})", attributes: []}}
    end

    list_opts = Keyword.put(options, :voice_resolver, resolver)

    assert {:ok, %{summaries: summaries}} =
             FlowVoiceSummaries.list(
               %Vxpipe.Calls.Principal{
                 tenant_key: tenant.key,
                 api_key_id: "key",
                 scopes: MapSet.new([:admin])
               },
               tenant.key,
               draft.flow_id,
               1,
               list_opts
             )

    assistant_key = FlowVoiceSummaries.field_key("assistant", "text_to_speech")
    assert summaries[assistant_key]["credential_name"] == "distinct"
    assert summaries[assistant_key]["id"] == "distinct"
    assert_received {:a24_scope, %{credential_name: "distinct", provider: "deepgram"}, "distinct"}

    defaults_key = FlowVoiceSummaries.defaults_field_key("text_to_speech")
    assert summaries[defaults_key]["credential_name"] == "office"
    assert_received {:a24_scope, %{credential_name: "office"}, "haley"}

    sts_switched =
      base
      |> put_in([:defaults, :model_type], "speech_to_speech")
      |> put_in([:participants, "assistant", :model_type], "llm")

    assert {:ok, saved2} =
             Flows.save(tenant.key, sts_switched, Keyword.put(options, :flow_id, draft.flow_id))

    assert saved2.revision == 2
    fields2 = FlowVoiceSummaries.voice_fields(sts_switched) |> Map.new(&{&1.field_key, &1})
    assert Map.has_key?(fields2, FlowVoiceSummaries.field_key("assistant", "text_to_speech"))

    assert fields2[FlowVoiceSummaries.field_key("assistant", "text_to_speech")].credential_name ==
             "distinct"

    llm_back =
      sts_switched
      |> put_in([:defaults, :model_type], "llm")
      |> put_in([:participants, "assistant", :model_type], "speech_to_speech")

    assert {:ok, saved3} =
             Flows.save(tenant.key, llm_back, Keyword.put(options, :flow_id, draft.flow_id))

    assert saved3.revision == 3
    fields3 = FlowVoiceSummaries.voice_fields(llm_back) |> Map.new(&{&1.field_key, &1})
    refute Map.has_key?(fields3, FlowVoiceSummaries.field_key("assistant", "text_to_speech"))
    assert Map.has_key?(fields3, FlowVoiceSummaries.field_key("assistant", "speech_to_speech"))

    assert {:ok, restored} =
             Flows.save(tenant.key, base, Keyword.put(options, :flow_id, draft.flow_id))

    assert restored.revision == 4

    assert FlowVoiceSummaries.voice_fields(restored.flow_definition) ==
             FlowVoiceSummaries.voice_fields(base)

    assert {:ok, _} = Flows.publish(tenant.key, draft.flow_id, 4, options)
  end

  def resolve(:a24_credentials, tenant_key, provider, name)
      when provider in ["deepgram", "google", "morse_code_api"] and
             name in ["office", "distinct", "speech", "default"] do
    {:ok,
     %Vxpipe.Calls.ResolvedProviderCredential{
       credential: %Vxpipe.Calls.ProviderCredential{
         id: "#{provider}-#{name}",
         tenant_key: tenant_key,
         owner: {:tenant, tenant_key},
         provider: provider,
         name: name,
         auth_kind: "api_key"
       },
       payload: %{"api_key" => "synthetic-#{provider}-#{name}"}
     }}
  end

  def resolve(_context, _tenant, _provider, _name), do: {:error, :not_found}
  def with_active(_context, _tenant_key, _requirements, operation), do: operation.()
end
