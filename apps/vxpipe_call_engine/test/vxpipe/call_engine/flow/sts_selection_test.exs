defmodule Vxpipe.CallEngine.Flow.STSSelectionTest do
  use ExUnit.Case, async: true

  alias Vxpipe.CallEngine.{Flow, CallInvocation, FlowCompiler}

  test "agent supports text, STS provider-transcript, and STS plus output STT modes" do
    assert {:ok, plan} =
             compile_with_agent_caps(%{
               speech_to_speech: %{provider: "morse", model: "morse", options: %{}}
             })

    caps = plan.participants["assistant"].capabilities
    assert caps.speech_to_speech.provider == "morse"
    assert caps.model_inference == nil
    assert caps.text_to_speech == nil
    assert caps.output_speech_to_text == nil

    assert {:ok, plan} =
             compile_with_agent_caps(%{
               speech_to_speech: %{
                 provider: "morse",
                 model: "morse",
                 options: %{output_transcript: false}
               },
               output_speech_to_text: %{provider: "morse", model: "morse", options: %{}}
             })

    caps = plan.participants["assistant"].capabilities
    assert caps.speech_to_speech.provider == "morse"
    assert caps.output_speech_to_text.provider == "morse"
  end

  test "agent output STT is required exactly when STS lacks output transcription" do
    assert {:error, _} =
             compile_with_agent_caps(%{
               speech_to_speech: %{
                 provider: "morse",
                 model: "morse",
                 options: %{output_transcript: false}
               }
             })

    assert {:error, _} =
             compile_with_agent_caps(%{
               speech_to_speech: %{provider: "morse", model: "morse", options: %{}},
               output_speech_to_text: %{provider: "morse", model: "morse", options: %{}}
             })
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

    assert {:ok, text} =
             compile_with_agent_caps(%{
               model_inference: llm,
               text_to_speech: speech,
               output_speech_to_text: speech
             })

    assert is_nil(text.participants["assistant"].capabilities.output_speech_to_text)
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

  test "caller STT may coexist with agent STS without inheriting the agent output slot" do
    assert {:ok, plan} =
             compile_with_agent_caps(
               %{speech_to_speech: %{provider: "morse", model: "morse", options: %{}}},
               %{speech_to_text: %{provider: "morse", model: "morse", options: %{}}}
             )

    assert plan.participants["caller"].capabilities.speech_to_text.provider == "morse"
    assert plan.participants["assistant"].capabilities.output_speech_to_text == nil
  end

  test "existing text-model selection still compiles unchanged" do
    assert {:ok, plan} =
             compile_with_agent_caps(%{
               model_inference: %{provider: "fixture", model: "echo", options: %{}},
               text_to_speech: %{provider: "morse", model: "morse"}
             })

    caps = plan.participants["assistant"].capabilities
    assert caps.model_inference.provider == "fixture"
    assert caps.speech_to_speech == nil
    assert caps.output_speech_to_text == nil
  end

  defp compile_with_agent_caps(agent_caps, caller_caps \\ %{}) do
    model_type =
      if Map.has_key?(agent_caps, :speech_to_speech), do: "speech_to_speech", else: "llm"

    source = %{
      schema_version: Flow.schema_version(),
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

    with {:ok, flow} <- Flow.new(source, resource_id: "sts", revision: 1),
         {:ok, invocation} <-
           CallInvocation.new(
             %{flow: %{id: "sts", revision: 1}, transport: %{type: "web"}},
             tenant_id: "tenant-sts",
             actor_id: "operator-sts"
           ) do
      FlowCompiler.compile(flow, invocation, %{host_tools: %{}})
    end
  end
end
