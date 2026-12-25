defmodule Vxpipe.CallEngine.CallVariablesFixture do
  @moduledoc false
  import ExUnit.Assertions
  import ExUnit.Callbacks
  alias Vxpipe.CallEngine.FlowDefinition
  alias Vxpipe.CallEngine.CallInvocation
  alias Vxpipe.CallEngine.Archive.Handoff
  alias Vxpipe.CallEngine.Archive.Supervisor, as: ArchiveSupervisor
  alias Vxpipe.CallEngine.FlowDefinitionCompiler
  alias Vxpipe.CallEngine.TestArchiveWriter

  @schema_version FlowDefinition.schema_version()
  def open_archive(options \\ []) do
    options =
      Keyword.merge(
        [
          writer: {TestArchiveWriter, self()},
          maximum_pending_facts: 4,
          retry_delay_ms: 5,
          drain_timeout_ms: 1_000
        ],
        options
      )

    assert {:ok, handoff} = ArchiveSupervisor.open(options)

    on_exit(fn ->
      if Process.alive?(handoff.subscriber) do
        Handoff.source_stopped(handoff, :test_cleanup)
      end
    end)

    handoff
  end

  def resolved_plan(input \\ flow_input()) do
    assert {:ok, flow} =
             FlowDefinition.new(input, resource_id: "support", revision: 1)

    invocation_input = %{
      flow: %{id: "support", revision: 1},
      initial_variables: %{
        "customer" => %{
          "id" => "customer-1",
          "profile" => %{
            "city" => "Exampleville",
            "postal_code" => "12345"
          }
        }
      },
      transport: %{type: "web"}
    }

    assert {:ok, invocation} =
             CallInvocation.new(invocation_input,
               tenant_id: "tenant-demo",
               actor_id: "actor-demo"
             )

    assert {:ok, plan} = FlowDefinitionCompiler.compile(flow, invocation, registries())
    plan
  end

  def flow_input do
    %{
      schema_version: @schema_version,
      incoming_call: %{caller: "caller", handled_by: "reception"},
      defaults: %{
        model_type: "llm",
        capabilities: %{
          speech_to_text: %{provider: "morse", model: "morse"},
          model_inference: %{provider: "fixture", model: "default"},
          text_to_speech: %{provider: "morse", model: "morse"}
        }
      },
      call_variables: %{
        sections: %{
          "customer" => %{
            schema: %{
              "type" => "object",
              "properties" => %{
                "id" => %{"type" => "string"},
                "profile" => %{
                  "type" => "object",
                  "properties" => %{
                    "city" => %{"type" => "string"},
                    "postal_code" => %{"type" => "string"}
                  },
                  "additionalProperties" => false
                }
              },
              "additionalProperties" => false
            }
          },
          "intake" => %{
            schema: %{
              "type" => "object",
              "properties" => %{
                "summary" => %{"type" => "string"},
                "priority" => %{"type" => "integer"},
                "address" => %{
                  "type" => "object",
                  "properties" => %{
                    "city" => %{"type" => "string"},
                    "postal_code" => %{"type" => "string"}
                  },
                  "additionalProperties" => false
                },
                "labels" => %{"type" => "array", "items" => %{"type" => "string"}},
                "note" => %{"type" => ["string", "null"]}
              },
              "additionalProperties" => false
            }
          },
          "private" => %{
            schema: %{
              "type" => "object",
              "properties" => %{"secret" => %{"type" => "string"}},
              "additionalProperties" => false
            }
          }
        }
      },
      participants: %{
        "caller" => %{
          type: "human",
          connection: %{service: "web", mode: "receive", admission: "start_call"}
        },
        "reception" => %{
          type: "agent",
          prompt: "Answer clearly.",
          variable_permissions: %{
            "customer" => ["read"],
            "intake" => ["read", "write"]
          }
        }
      }
    }
  end

  defp registries do
    %{
      host_tools: %{}
    }
  end
end
