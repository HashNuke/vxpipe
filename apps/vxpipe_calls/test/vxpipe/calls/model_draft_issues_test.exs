defmodule Vxpipe.Calls.ModelDraftIssuesTest do
  use ExUnit.Case, async: true

  alias Vxpipe.Calls.{
    Administration,
    FlowAuthoring,
    Flows,
    InstallationOperator,
    TestMemoryRepository
  }

  test "credential failures retain the identity of consumers sharing a call default" do
    source = %{
      schema_version: Vxpipe.CallEngine.FlowDefinition.schema_version(),
      incoming_call: %{caller: "caller", handled_by: "agent"},
      defaults: %{
        model_type: "llm",
        capabilities: %{model_inference: %{provider: "google", model: "gemini-2.5-flash"}}
      },
      participants: %{
        "caller" => %{
          type: "human",
          connection: %{service: "web", mode: "receive", admission: "start_call"}
        },
        "agent" => %{type: "agent", prompt: "Help."},
        "second" => %{type: "agent", prompt: "Help again."}
      }
    }

    assert {:ok, flow} = Vxpipe.CallEngine.FlowDefinition.new(source, resource_id: "flow", revision: 1)

    assert {:error, %{code: :provider_credential_unavailable, details: details} = error} =
             Vxpipe.Calls.FlowCredentials.check(flow, "tenant", [])

    assert details["path"] == ["defaults", "capabilities", "model_inference"]

    assert Enum.uniq_by(details["consumers"], & &1["owner"]) |> Enum.map(& &1["owner"]) == [
             "agent",
             "second"
           ]

    assert Enum.map(details["consumers"], & &1["purpose"]) == [
             "agent_reply",
             "caller_idle",
             "agent_reply",
             "caller_idle"
           ]

    assert {422, public} = Vxpipe.Calls.FlowErrors.response(error)
    assert public.reason =~ "agent, second"
  end

  test "published model choices survive call and participant switches, JSON reload and an incomplete native draft" do
    repo = start_supervised!(TestMemoryRepository)

    options = [
      credential_repository: TestMemoryRepository.credential_repository(repo),
      flow_repository: TestMemoryRepository.flow_repository(repo),
      provider_credential_repository: {__MODULE__, self()},
      registries: %{host_tools: %{}}
    ]

    assert {:ok, tenant, _} = Administration.bootstrap_tenant("Model switches", [:admin], options)
    actor = InstallationOperator.authority()

    named_voice = %{
      "provider" => "google",
      "model" => "gemini-3.1-flash-tts-preview",
      "credential_name" => "billing-voice",
      "options" => %{"voice" => "Kore"}
    }

    caps = %{
      "model_inference" => %{"provider" => "fixture", "model" => "test"},
      "text_to_speech" => %{"provider" => "morse", "model" => "morse"},
      "speech_to_text" => %{"provider" => "morse", "model" => "morse"},
      "speech_to_speech" => %{"provider" => "morse", "model" => "morse"}
    }

    source = %{
      "schema_version" => Vxpipe.CallEngine.FlowDefinition.schema_version(),
      "incoming_call" => %{"caller" => "caller", "handled_by" => "agent"},
      "defaults" => %{"model_type" => "llm", "capabilities" => caps},
      "participants" => %{
        "caller" => %{
          "type" => "human",
          "connection" => %{"service" => "web", "mode" => "receive", "admission" => "start_call"}
        },
        "agent" => %{
          "type" => "agent",
          "prompt" => "Help.",
          "capabilities" => %{"text_to_speech" => named_voice}
        }
      }
    }

    assert {:ok, first} = FlowAuthoring.save(actor, tenant.key, source, options)
    assert_received :named_voice_lookup

    assert {:ok, _} =
             FlowAuthoring.publish(actor, tenant.key, first.flow_id, first.revision, options)

    save = fn previous, next ->
      options = Keyword.merge(options, flow_id: first.flow_id, base_revision: previous.revision)
      assert {:ok, saved} = FlowAuthoring.save(actor, tenant.key, next, options)
      assert {:ok, fetched} = Flows.fetch(tenant.key, first.flow_id, saved.revision, options)
      assert fetched.flow_definition |> JSON.encode!() |> JSON.decode!() == fetched.flow_definition

      assert get_in(fetched.flow_definition, ["participants", "agent", "capabilities", "text_to_speech"]) ==
               named_voice

      fetched
    end

    native = save.(first, put_in(first.flow_definition, ["defaults", "model_type"], "speech_to_speech"))
    assert native.flow_definition["defaults"]["capabilities"] == caps

    assert {:ok, _} =
             FlowAuthoring.publish(actor, tenant.key, native.flow_id, native.revision, options)

    overridden =
      save.(native, put_in(native.flow_definition, ["participants", "agent", "model_type"], "llm"))

    {_, incomplete_source} =
      pop_in(overridden.flow_definition, ["defaults", "capabilities", "speech_to_speech"])

    {_, inherited_source} = pop_in(incomplete_source, ["participants", "agent", "model_type"])
    incomplete = save.(overridden, inherited_source)

    assert [
             %{
               "details" => %{
                 "path" => ["defaults", "capabilities", "speech_to_speech"],
                 "consumer" => "agent"
               }
             }
           ] = incomplete.validation_errors

    assert {:error, {:flow_not_publishable, _}} =
             FlowAuthoring.publish(
               actor,
               tenant.key,
               incomplete.flow_id,
               incomplete.revision,
               options
             )

    restored = save.(incomplete, put_in(incomplete.flow_definition, ["defaults", "model_type"], "llm"))
    assert restored.validation_errors == []

    assert {:ok, _} =
             FlowAuthoring.publish(
               actor,
               tenant.key,
               restored.flow_id,
               restored.revision,
               options
             )
  end

  def resolve(observer, tenant, "google", "billing-voice") do
    send(observer, :named_voice_lookup)

    {:ok,
     %Vxpipe.Calls.ResolvedProviderCredential{
       credential: %Vxpipe.Calls.ProviderCredential{
         id: "test-voice",
         tenant_key: tenant,
         provider: "google",
         name: "billing-voice",
         auth_kind: "api_key"
       },
       payload: %{"api_key" => "test-voice"}
     }}
  end

  def with_active(_observer, _tenant, _requirements, operation), do: operation.()

  test "an author can save, reload, correct and publish a draft missing required models" do
    repo = start_supervised!(TestMemoryRepository)

    options = [
      credential_repository: TestMemoryRepository.credential_repository(repo),
      flow_repository: TestMemoryRepository.flow_repository(repo),
      registries: %{host_tools: %{}}
    ]

    assert {:ok, tenant, _} = Administration.bootstrap_tenant("Model drafts", [:admin], options)
    actor = InstallationOperator.authority()

    source = %{
      schema_version: Vxpipe.CallEngine.FlowDefinition.schema_version(),
      incoming_call: %{caller: "caller", handled_by: "agent"},
      defaults: %{
        model_type: "llm",
        capabilities: %{
          model_inference: %{provider: "fixture", model: "test"},
          speech_to_text: %{provider: "morse", model: "morse"}
        }
      },
      participants: %{
        "caller" => %{
          type: "human",
          connection: %{service: "web", mode: "receive", admission: "start_call"}
        },
        "agent" => %{
          type: "agent",
          prompt: "Help.",
          guardrails: %{before_turn: [%{question: "Is this relevant?", required_answer: "yes"}]}
        }
      }
    }

    assert {:ok, saved} = FlowAuthoring.save(actor, tenant.key, source, options)
    assert {:ok, stored} = Flows.fetch(tenant.key, saved.flow_id, 1, options)
    errors = stored.validation_errors

    assert Enum.sort(
             for %{
                   "code" => "missing_model_selection",
                   "details" => %{"path" => path, "consumer" => "agent"}
                 } <- errors,
                 do: path
           ) ==
             [
               ["defaults", "capabilities", "decisions"],
               ["defaults", "capabilities", "text_to_speech"]
             ]

    assert {:error, {:flow_not_publishable, ^errors}} =
             FlowAuthoring.publish(actor, tenant.key, saved.flow_id, 1, options)

    fixed =
      source
      |> put_in([:defaults, :capabilities, :text_to_speech], %{provider: "morse", model: "morse"})
      |> put_in([:defaults, :capabilities, :decisions], %{provider: "fixture", model: "fixture"})

    assert {:ok, %{revision: 2, validation_errors: []}} =
             FlowAuthoring.save(
               actor,
               tenant.key,
               fixed,
               Keyword.put(options, :flow_id, saved.flow_id)
             )

    assert {:ok, _} = FlowAuthoring.publish(actor, tenant.key, saved.flow_id, 2, options)
  end

  test "missing caller STT saves as a draft issue and publishes after correction" do
    repo = start_supervised!(TestMemoryRepository)

    options = [
      credential_repository: TestMemoryRepository.credential_repository(repo),
      flow_repository: TestMemoryRepository.flow_repository(repo),
      registries: %{host_tools: %{}}
    ]

    assert {:ok, tenant, _} =
             Administration.bootstrap_tenant("Caller STT drafts", [:admin], options)

    actor = InstallationOperator.authority()

    source = %{
      schema_version: Vxpipe.CallEngine.FlowDefinition.schema_version(),
      incoming_call: %{caller: "caller", handled_by: "agent"},
      defaults: %{
        model_type: "llm",
        capabilities: %{
          model_inference: %{provider: "fixture", model: "test"},
          text_to_speech: %{provider: "morse", model: "morse"}
        }
      },
      participants: %{
        "caller" => %{
          type: "human",
          connection: %{service: "web", mode: "receive", admission: "start_call"}
        },
        "agent" => %{type: "agent", prompt: "Help."}
      }
    }

    assert {:ok, saved} = FlowAuthoring.save(actor, tenant.key, source, options)

    assert [
             %{
               "code" => "missing_model_selection",
               "details" => %{
                 "path" => ["defaults", "capabilities", "speech_to_text"],
                 "consumer" => "caller",
                 "purpose" => "caller_recognition"
               }
             }
           ] = saved.validation_errors

    assert {:ok, stored} = Flows.fetch(tenant.key, saved.flow_id, 1, options)

    assert [
             %{
               "code" => "missing_model_selection",
               "details" => %{
                 "path" => ["defaults", "capabilities", "speech_to_text"],
                 "consumer" => "caller",
                 "purpose" => "caller_recognition"
               }
             }
           ] = stored.validation_errors

    assert [
             %{
               reason:
                 "This flow requires caller speech recognition. Choose a model in Call settings → Models → Speech-to-Text."
             }
           ] =
             Vxpipe.Calls.FlowErrors.validation_errors(stored.validation_errors)

    assert {:error, {:flow_not_publishable, _}} =
             FlowAuthoring.publish(actor, tenant.key, saved.flow_id, 1, options)

    fixed =
      put_in(source, [:defaults, :capabilities, :speech_to_text], %{
        provider: "morse",
        model: "morse"
      })

    assert {:ok, %{revision: 2, validation_errors: []}} =
             FlowAuthoring.save(
               actor,
               tenant.key,
               fixed,
               Keyword.put(options, :flow_id, saved.flow_id)
             )

    assert {:ok, _} = FlowAuthoring.publish(actor, tenant.key, saved.flow_id, 2, options)
  end

  test "a missing transfer briefing voice survives draft fetch and blocks publish until corrected" do
    repo = start_supervised!(TestMemoryRepository)

    options = [
      credential_repository: TestMemoryRepository.credential_repository(repo),
      flow_repository: TestMemoryRepository.flow_repository(repo),
      registries: %{host_tools: %{}}
    ]

    assert {:ok, tenant, _} = Administration.bootstrap_tenant("Staff briefing", [:admin], options)
    actor = InstallationOperator.authority()

    direct = %{
      type: "human",
      connection: %{service: "web", mode: "receive", admission: "start_call"}
    }

    source = %{
      schema_version: Vxpipe.CallEngine.FlowDefinition.schema_version(),
      incoming_call: %{caller: "customer", handled_by: "reception"},
      defaults: %{model_type: "llm", capabilities: %{}},
      participants: %{
        "customer" => direct,
        "reception" => direct,
        "staff" => put_in(direct.connection.admission, "transfer")
      }
    }

    assert {:ok, saved} = FlowAuthoring.save(actor, tenant.key, source, options)
    assert {:ok, stored} = Flows.fetch(tenant.key, saved.flow_id, saved.revision, options)

    assert [
             %{
               "code" => "missing_model_selection",
               "details" => %{
                 "consumer" => "staff",
                 "purpose" => "staff_briefing",
                 "path" => ["defaults", "capabilities", "text_to_speech"],
                 "reason" =>
                   "staff needs a briefing voice. Choose Text-to-Speech on this participant or in Call settings → Models."
               }
             }
           ] = issues = stored.validation_errors

    assert saved.validation_errors == issues

    assert {:error, {:flow_not_publishable, ^issues}} =
             FlowAuthoring.publish(actor, tenant.key, saved.flow_id, saved.revision, options)

    corrected =
      put_in(source, [:participants, "staff", :capabilities], %{
        text_to_speech: %{provider: "morse", model: "morse"}
      })

    assert {:ok, %{revision: 2, validation_errors: []}} =
             FlowAuthoring.save(
               actor,
               tenant.key,
               corrected,
               Keyword.put(options, :flow_id, saved.flow_id)
             )

    assert {:ok, _} = FlowAuthoring.publish(actor, tenant.key, saved.flow_id, 2, options)
  end

  test "staff STT override survives reload and works with no call STT" do
    repo = start_supervised!(TestMemoryRepository)

    options = [
      credential_repository: TestMemoryRepository.credential_repository(repo),
      flow_repository: TestMemoryRepository.flow_repository(repo),
      registries: %{host_tools: %{}}
    ]

    assert {:ok, tenant, _} =
             Administration.bootstrap_tenant("Staff STT override", [:admin], options)

    actor = InstallationOperator.authority()

    source = %{
      schema_version: Vxpipe.CallEngine.FlowDefinition.schema_version(),
      incoming_call: %{caller: "caller", handled_by: "agent"},
      defaults: %{
        model_type: "speech_to_speech",
        capabilities: %{
          text_to_speech: %{provider: "morse", model: "morse"},
          speech_to_speech: %{
            provider: "morse",
            model: "morse",
            options: %{turn_control: "provider"}
          }
        }
      },
      participants: %{
        "caller" => %{
          type: "human",
          connection: %{service: "web", mode: "receive", admission: "start_call"}
        },
        "agent" => %{type: "agent", prompt: "Help."},
        "staff" => %{
          type: "human",
          connection: %{service: "web", mode: "receive", admission: "transfer"},
          capabilities: %{speech_to_text: %{provider: "morse", model: "morse"}}
        }
      }
    }

    assert {:ok, saved} = FlowAuthoring.save(actor, tenant.key, source, options)
    assert saved.validation_errors == []

    assert {:ok, stored} = Flows.fetch(tenant.key, saved.flow_id, 1, options)
    assert stored.validation_errors == []

    assert get_in(stored.flow_definition, [
             "participants",
             "staff",
             "capabilities",
             "speech_to_text",
             "provider"
           ]) == "morse"

    assert {:ok, _} = FlowAuthoring.publish(actor, tenant.key, saved.flow_id, 1, options)
  end
end
