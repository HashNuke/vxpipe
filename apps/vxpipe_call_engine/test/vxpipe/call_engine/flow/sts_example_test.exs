defmodule Vxpipe.CallEngine.Flow.STSExampleTest do
  use ExUnit.Case, async: true

  alias Vxpipe.CallEngine.{CallInvocation, FlowDefinition, FlowDefinitionCompiler}

  test "morse STS flow example compiles to an agent STS selection without a text model" do
    source = %{
      schema_version: FlowDefinition.schema_version(),
      name: "Morse STS example",
      incoming_call: %{caller: "caller", handled_by: "assistant"},
      defaults: %{model_type: "speech_to_speech", capabilities: %{}},
      participants: %{
        "caller" => %{
          type: "human",
          connection: %{service: "web", mode: "receive", admission: "start_call"}
        },
        "assistant" => %{
          type: "agent",
          prompt: "Answer briefly with Morse speech.",
          first_message: %{mode: "wait_for_input"},
          tools: %{},
          transfers: [],
          capabilities: %{
            speech_to_speech: %{provider: "morse", model: "morse", options: %{}}
          }
        }
      }
    }

    assert {:ok, flow} = FlowDefinition.new(source, resource_id: "sts-example", revision: 1)

    assert {:ok, invocation} =
             CallInvocation.new(
               %{flow: %{id: "sts-example", revision: 1}, transport: %{type: "web"}},
               tenant_id: "tenant-sts-example",
               actor_id: "operator-sts-example"
             )

    assert {:ok, plan} = FlowDefinitionCompiler.compile(flow, invocation, %{host_tools: %{}})
    assistant = plan.participants["assistant"]
    assert assistant.capabilities.speech_to_speech.provider == "morse"
    assert assistant.capabilities.model_inference == nil
    assert assistant.capabilities.text_to_speech == nil

    assert File.exists?(
             Path.join([File.cwd!(), "..", "..", "examples", "flows", "sts-morse.json"])
           )
  end
end
