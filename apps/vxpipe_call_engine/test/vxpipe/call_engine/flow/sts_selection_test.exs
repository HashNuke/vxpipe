defmodule Vxpipe.CallEngine.Flow.STSSelectionTest do
  use ExUnit.Case, async: true

  alias Vxpipe.CallEngine.{FlowDefinition, CallInvocation, FlowDefinitionCompiler}

  test "the removed output recognizer is rejected in an agent or call default" do
    speech = %{provider: "morse", model: "morse"}
    agent = %{speech_to_speech: speech}

    assert {:error, error} =
             compile_with_agent_caps(Map.put(agent, :output_speech_to_text, speech))

    assert error.code == :invalid_flow

    assert error.details["path"] == [
             "participants",
             "assistant",
             "capabilities",
             "output_speech_to_text"
           ]

    assert {:error, error} = compile_with_agent_caps(agent, %{output_speech_to_text: speech})
    assert error.code == :invalid_flow
    assert error.details["path"] == ["defaults", "capabilities", "output_speech_to_text"]
  end

  test "inactive response selections stay out of the selected runtime" do
    speech = %{provider: "morse", model: "morse"}
    llm = %{provider: "fixture", model: "echo"}

    assert {:ok, native} =
             compile_with_agent_caps(%{
               model_inference: llm,
               text_to_speech: speech,
               speech_to_speech: speech
             })

    native_caps = native.participants["assistant"].capabilities
    assert native_caps.speech_to_speech.provider == "morse"
    assert is_nil(native_caps.model_inference) and is_nil(native_caps.text_to_speech)
  end

  test "turn-control selection is independent of transcript sources" do
    for turn_control <- ["provider", "external", "hybrid"] do
      assert {:ok, plan} =
               compile_with_agent_caps(
                 %{
                   speech_to_speech: %{
                     provider: "morse",
                     model: "morse",
                     options: %{turn_control: turn_control}
                   }
                 },
                 %{speech_to_text: %{provider: "morse", model: "morse", options: %{}}}
               )

      caps = plan.participants["assistant"].capabilities
      assert caps.speech_to_speech.provider == "morse"
      assert caps.speech_to_speech.options == %{"turn_control" => turn_control}
    end

    assert {:error, _} =
             compile_with_agent_caps(%{
               speech_to_speech: %{
                 provider: "morse",
                 model: "morse",
                 options: %{turn_control: "automatic"}
               }
             })
  end

  test "caller STT may coexist with agent STS" do
    assert {:ok, plan} =
             compile_with_agent_caps(
               %{speech_to_speech: %{provider: "morse", model: "morse", options: %{}}},
               %{speech_to_text: %{provider: "morse", model: "morse", options: %{}}}
             )

    assert plan.participants["caller"].capabilities.speech_to_text.provider == "morse"
    assert plan.participants["assistant"].capabilities.speech_to_speech.provider == "morse"
  end

  test "existing text-model selection still compiles unchanged" do
    assert {:ok, plan} =
             compile_with_agent_caps(
               %{
                 model_inference: %{provider: "fixture", model: "echo", options: %{}},
                 text_to_speech: %{provider: "morse", model: "morse"}
               },
               %{speech_to_text: %{provider: "morse", model: "morse"}}
             )

    caps = plan.participants["assistant"].capabilities
    assert caps.model_inference.provider == "fixture"
    assert caps.speech_to_speech == nil
  end

  defp compile_with_agent_caps(agent_caps, caller_caps \\ %{}) do
    model_type =
      if Map.has_key?(agent_caps, :speech_to_speech), do: "speech_to_speech", else: "llm"

    source = %{
      schema_version: FlowDefinition.schema_version(),
      name: "STS selection",
      incoming_call: %{caller: "caller", handled_by: "assistant"},
      defaults: %{model_type: model_type, capabilities: caller_caps},
      participants: %{
        "caller" => %{
          type: "human",
          connection: %{service: "web", mode: "receive", admission: "start_call"}
        },
        "assistant" => %{
          type: "agent",
          prompt: "Answer briefly.",
          first_message: %{mode: "wait_for_input"},
          tools: %{},
          transfers: [],
          capabilities: agent_caps
        }
      }
    }

    with {:ok, flow} <- FlowDefinition.new(source, resource_id: "sts", revision: 1),
         {:ok, invocation} <-
           CallInvocation.new(
             %{flow: %{id: "sts", revision: 1}, transport: %{type: "web"}},
             tenant_id: "tenant-sts",
             actor_id: "operator-sts"
           ) do
      FlowDefinitionCompiler.compile(flow, invocation, %{host_tools: %{}})
    end
  end
end
