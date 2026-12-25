defmodule Vxpipe.Calls.EntryOpeningDraftTest do
  use ExUnit.Case, async: true

  alias Vxpipe.Calls.{
    Administration,
    FlowAuthoring,
    Flows,
    FlowVoiceSummaries,
    InstallationOperator
  }

  alias Vxpipe.Calls.TestMemoryRepository

  test "a text opening with no effective voice saves as a draft issue and publishes after correction" do
    repo = start_supervised!(TestMemoryRepository)

    options = [
      credential_repository: TestMemoryRepository.credential_repository(repo),
      flow_repository: TestMemoryRepository.flow_repository(repo),
      registries: %{host_tools: %{}}
    ]

    assert {:ok, tenant, _} =
             Administration.bootstrap_tenant("Entry opening drafts", [:admin], options)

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
          capabilities: %{text_to_speech: %{provider: "morse", model: "morse"}}
        },
        "__entry__" => %{
          type: "entry",
          opening: %{type: "text", text: "Thanks for calling Northfield."}
        }
      }
    }

    assert {:ok, saved} = FlowAuthoring.save(actor, tenant.key, source, options)

    reason =
      "Choose an Entry voice or set Call settings → Models → Text-to-Speech for the spoken opening."

    assert [
             %{
               "code" => "missing_model_selection",
               "details" => %{
                 "consumer" => "__entry__",
                 "purpose" => "opening",
                 "path" => ["participants", "__entry__", "opening"],
                 "reason" => ^reason
               }
             }
           ] = saved.validation_errors

    assert {:ok, stored} = Flows.fetch(tenant.key, saved.flow_id, saved.revision, options)
    assert stored.validation_errors == saved.validation_errors

    assert [%{reason: ^reason, path: ["participants", "__entry__", "opening"]}] =
             Vxpipe.Calls.FlowErrors.validation_errors(stored.validation_errors)

    assert {:error, {:flow_not_publishable, errors}} =
             FlowAuthoring.publish(actor, tenant.key, saved.flow_id, saved.revision, options)

    assert errors == stored.validation_errors

    corrected =
      put_in(source, [:participants, "__entry__", :capabilities], %{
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

  test "entry text opening resolves an inherited voice summary under the entry participant" do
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
          "opening" => %{"type" => "text", "text" => "Thanks for calling Northfield."}
        }
      }
    }

    fields = FlowVoiceSummaries.voice_fields(source)
    entry_key = FlowVoiceSummaries.field_key("__entry__", "text_to_speech")

    assert %{participant: "__entry__", capability: "text_to_speech", voice_id: "morse"} =
             Enum.find(fields, &(&1.field_key == entry_key))
  end
end
